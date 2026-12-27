// diar_nemotron.zig — NVIDIA Nemotron 3 Diarization (99.2M parameters, up to 8
// speakers) on Zig + Metal. Reads NVIDIA's Q8 GGUF as published.
//
//   mel 128 × 8 frames ─ linear ─► 512 ─┐
//   speaker cache + FIFO (512-d rows) ──┴► 31 pre-norm RoPE blocks (GPU)
//     ─► linear 192 ─► conv ×8 upsample ─► ReLU MLP ─► 8 sigmoids per 10 ms
//
// The encoder re-reads the whole cache and FIFO each step, so speaker slots stay
// put; the head runs on the CPU, only on the rows that are used.
// Structure follows NeMo-Speech.cpp v0.4.0 (Apache-2.0). Weights: OpenMDW-1.1.
const std = @import("std");
const host = @import("host.zig");
const mtl = @import("metal_backend.zig");
const gguf = @import("gguf.zig");
pub const state = @import("diar_nemotron_state.zig");

pub const N_SPK = state.N_SPK;
pub const Frame = [N_SPK]f32;
const D = state.D;
const SUB = state.SUB;
const N_MELS = state.N_MELS;
pub const N_LAYERS = 31;
const N_HEADS = 8;
const D_FF = 2048;
const H = 192; // head width
const EPS: f32 = 1e-5;
const TILE = 64; // attention kernels read keys and values in whole tiles

extern "c" fn cblas_sgemm(order: c_int, ta: c_int, tb: c_int, m: c_int, n: c_int, k: c_int, alpha: f32, a: [*]const f32, lda: c_int, b: [*]const f32, ldb: c_int, beta: f32, c: [*]f32, ldc: c_int) void;

const Q8 = struct { qs: [*]i8, scales: [*]f16 };
pub const Norm = struct { gamma: [*]f32, beta: [*]f32 };
const Layer = struct {
    norm1: Norm,
    qkv: Q8,
    out: Q8,
    out_bias: [*]f32,
    norm2: Norm,
    ff1: Q8,
    ff1_bias: [*]f32,
    ff2: Q8,
    ff2_bias: [*]f32,
};

/// CPU linear layer, weight [out][in].
const Linear = struct {
    w: []f32,
    b: []f32, // empty = no bias
    n_in: usize,

    fn apply(self: Linear, x: []const f32, y: []f32) void {
        const n_out = self.w.len / self.n_in;
        const rows = x.len / self.n_in;
        std.debug.assert(y.len == rows * n_out);
        if (rows == 0) return;
        cblas_sgemm(101, 111, 112, @intCast(rows), @intCast(n_out), @intCast(self.n_in), 1, x.ptr, @intCast(self.n_in), self.w.ptr, @intCast(self.n_in), 0, y.ptr, @intCast(n_out));
        if (self.b.len > 0) for (0..rows) |r| {
            for (y[r * n_out ..][0..n_out], self.b) |*v, b| v.* += b;
        };
    }
};

fn relu(x: []f32) void {
    for (x) |*v| v.* = @max(v.*, 0);
}

/// A graphics chip that can take over `Model.encode` from the CPU build. False
/// means the CPU has to do it.
pub var accelerator: ?*const fn (x: [*]const f32, rows: u32, y: [*]f16) bool = null;

pub const Model = struct {
    lane: mtl.Lane,
    k_gemm: mtl.Function,
    k_norm: mtl.Function,
    k_residual_norm: mtl.Function,
    k_bias: mtl.Function,
    k_gelu: mtl.Function,
    k_rope: mtl.Function,
    k_attention: mtl.Function,
    /// Metal 4 tensor kernels (macOS 26+); null falls back to the ones above.
    m4: ?struct { gemm: mtl.Function, attention: mtl.Function },
    zero_bias: [*]f32,
    layers: [N_LAYERS]Layer,
    final_norm: Norm,
    embed_gamma: []f32,
    embed_beta: []f32,
    stack: Linear, // 8 mel frames → 512
    proj: Linear, // 512 → 192
    upsample: Linear, // 3 × 192 → 8 × 192 (the conv, as a linear layer over its window)
    hidden: Linear,
    speakers: Linear,
    mel_basis: []f32,
    silence: [D]f32,
    // GPU scratch for up to `max_frames` rows
    max_frames: usize,
    x: [*]f32,
    y: [*]f16,
    qkv: [*]f16,
    q: [*]f16,
    k: [*]f16,
    v: [*]f16,
    o: [*]f16,
    ff: [*]f16,
    rot: [*][2]f32,

    /// Loads the weights and allocates every GPU buffer, so inference can then
    /// run on a thread of its own. `mtl.loadLibrary` must have run. Lives until
    /// the process ends.
    pub fn load(a: std.mem.Allocator, path: []const u8, geo: state.Geometry) !*Model {
        try geo.validate();
        const bytes = try host.readFile(u8, a, path, 256 * 1024 * 1024);
        defer a.free(bytes);
        var file = try gguf.File.parse(a, bytes);
        defer file.deinit(a);
        const f = Loader{ .file = file, .a = a };

        const self = try a.create(Model);
        errdefer a.destroy(self);
        try self.reserve(geo.maxFrames());
        for (&self.layers, 0..) |*l, i| {
            var buf: [64]u8 = undefined;
            const pre = try std.fmt.bufPrint(&buf, "encoder.layers.{d}.", .{i});
            l.* = .{
                .norm1 = try f.gpuNorm(pre, "norm1"),
                .qkv = try f.gpuQ8(pre, "attn.w_qkv.weight", D, 3 * D),
                .out = try f.gpuQ8(pre, "attn.out_proj.weight", D, D),
                .out_bias = try f.gpuVec(pre, "attn.out_proj.bias", D),
                .norm2 = try f.gpuNorm(pre, "norm2"),
                .ff1 = try f.gpuQ8(pre, "ffn.net.0.weight", D, D_FF),
                .ff1_bias = try f.gpuVec(pre, "ffn.net.0.bias", D_FF),
                .ff2 = try f.gpuQ8(pre, "ffn.net.3.weight", D_FF, D),
                .ff2_bias = try f.gpuVec(pre, "ffn.net.3.bias", D),
            };
        }
        self.final_norm = try f.gpuNorm("", "encoder.final_norm");
        self.embed_gamma = try f.floats("encoder.embed_norm.weight", .f32, &.{D});
        self.embed_beta = try f.floats("encoder.embed_norm.bias", .f32, &.{D});
        self.stack = .{ .w = try f.floats("encoder.pre_encode.proj.weight", .q8_0, &.{ N_MELS * SUB, D }), .b = &.{}, .n_in = N_MELS * SUB };
        self.proj = try f.linear("encoder_proj", .q8_0, D, H);
        self.hidden = try f.linear("head.first_hidden_to_hidden", .f32, H, H);
        self.speakers = try f.linear("head.single_hidden_to_spks", .f32, H, N_SPK);
        self.upsample = .{
            .w = try f.floats("subpixel_upsample.weight", .f16, &.{ 3, H, H * SUB }),
            .b = try f.floats("subpixel_upsample.bias", .f32, &.{H * SUB}),
            .n_in = 3 * H,
        };
        self.mel_basis = try f.floats("preprocessor.fb", .f32, &.{ 257, N_MELS });
        const sil = try f.floats("learnable_sil_emb", .f32, &.{D});
        @memcpy(&self.silence, sil);
        a.free(sil);
        return self;
    }

    /// Kernels, positions and working memory for up to `frames` rows: all that
    /// `layersOn` needs besides the weights.
    pub fn reserve(self: *Model, frames: usize) !void {
        self.lane = try mtl.Lane.create();
        self.k_gemm = try mtl.getFunction("mul_mm_q8");
        self.k_norm = try mtl.getFunction("layer_norm_f16");
        self.k_residual_norm = try mtl.getFunction("bias_res_ln_f16");
        self.k_bias = try mtl.getFunction("bias_add_f16");
        self.k_gelu = try mtl.getFunction("gelu_f16");
        self.k_rope = try mtl.getFunction("rope_split_qkv");
        self.k_attention = try mtl.getFunction("flash_attention_enc_f16");
        self.m4 = null;
        if (!std.mem.eql(u8, host.getenv("DIAR_M4") orelse "1", "0")) m4: {
            const gemm_fn = mtl.getFunction("m4_gemm_q8tg") catch break :m4;
            const attention_fn = mtl.getFunction("m4_flash_enc") catch break :m4;
            self.m4 = .{ .gemm = gemm_fn, .attention = attention_fn };
        }
        const zeros = try mtl.allocSlice(f32, D_FF);
        @memset(zeros, 0);
        self.zero_bias = zeros.ptr;

        self.max_frames = frames;
        const rows = std.mem.alignForward(usize, self.max_frames, TILE);
        self.x = (try mtl.allocSlice(f32, rows * D)).ptr;
        self.y = (try mtl.allocSlice(f16, rows * D)).ptr;
        self.qkv = (try mtl.allocSlice(f16, rows * 3 * D)).ptr;
        self.q = (try mtl.allocSlice(f16, rows * D)).ptr;
        self.k = (try mtl.allocSlice(f16, rows * D)).ptr;
        self.v = (try mtl.allocSlice(f16, rows * D)).ptr;
        self.o = (try mtl.allocSlice(f16, rows * D)).ptr;
        self.ff = (try mtl.allocSlice(f16, rows * D_FF)).ptr;
        self.rot = (try mtl.allocSlice([2]f32, rows * 32)).ptr;
        for (0..rows) |t| for (0..32) |j| {
            const theta = @as(f64, @floatFromInt(t)) * std.math.pow(f64, 10000, -@as(f64, @floatFromInt(j)) / 32);
            self.rot[t * 32 + j] = .{ @floatCast(@cos(theta)), @floatCast(@sin(theta)) };
        };
    }

    /// Mel frames → encoder input rows; a partial last group is zero-padded.
    fn embed(self: *const Model, a: std.mem.Allocator, mel: []const f32) ![]f32 {
        const t = (mel.len / N_MELS + SUB - 1) / SUB;
        const stacked = try a.alloc(f32, t * N_MELS * SUB);
        defer a.free(stacked);
        @memcpy(stacked[0..mel.len], mel);
        @memset(stacked[mel.len..], 0);
        const out = try a.alloc(f32, t * D);
        self.stack.apply(stacked, out);
        return out;
    }

    /// Runs the encoder over `prefix` followed by `chunk`; the normalised
    /// output is left in `self.y`. Returns the number of rows.
    fn encode(self: *Model, prefix: []const f32, chunk: []const f32) !usize {
        const n = (prefix.len + chunk.len) / D;
        std.debug.assert(n > 0 and n <= self.max_frames);
        self.embedNorm(prefix, 0);
        self.embedNorm(chunk, prefix.len / D);

        const t: u32 = @intCast(n);
        if (mtl.cpu_build) if (accelerator) |encodes| if (encodes(self.x, t, self.y)) return n;
        try self.layersOn(t);
        return n;
    }

    /// The transformer layers: `self.x` to `self.y`.
    pub fn layersOn(self: *Model, t: u32) !void {
        const rows = std.mem.alignForward(u32, t, TILE);
        const d: u32 = D;
        const l = self.lane;
        errdefer l.wait() catch {}; // leave no half-encoded command buffer
        const per_row = [3]u32{ t, 1, 1 };
        const group = [3]u32{ 256, 1, 1 };
        try l.run(self.k_norm, per_row, group, .{ self.x, self.y, self.layers[0].norm1.gamma, self.layers[0].norm1.beta, d, EPS });
        for (&self.layers, 0..) |*w, i| {
            try self.gemm(self.y, w.qkv, self.qkv, t, 3 * D, D);
            try l.run(self.k_rope, .{ rows * D / 256, 1, 1 }, group, .{ self.qkv, self.q, self.k, self.v, self.rot, t, rows, d });
            if (self.m4) |m4| {
                try l.run(m4.attention, .{ N_HEADS, rows / 64, 1 }, .{ 128, 1, 1 }, .{ self.o, self.q, self.k, self.v, t, @as(u32, N_HEADS) });
            } else {
                try l.run(self.k_attention, .{ N_HEADS, (t + 31) / 32, 1 }, .{ 128, 1, 1 }, .{ self.o, self.q, self.k, self.v, t, @as(u32, D / N_HEADS), @as(u32, N_HEADS) });
            }
            // `qkv` is free again: it holds the projected attention output.
            try self.gemm(self.o, w.out, self.qkv, t, D, D);
            try l.run(self.k_residual_norm, per_row, group, .{ self.x, self.qkv, w.out_bias, self.y, w.norm2.gamma, w.norm2.beta, d, EPS });
            if (self.m4) |m4| {
                try l.run(m4.gemm, .{ D_FF / 64, rows / 64, 1 }, .{ 128, 1, 1 }, .{ self.y, w.ff1.qs, w.ff1.scales, self.ff, w.ff1_bias, t, @as(u32, D_FF), d, @as(u32, 1) });
            } else {
                try self.gemm(self.y, w.ff1, self.ff, t, D_FF, D);
                const ff_groups = [3]u32{ t * D_FF / 256, 1, 1 };
                try l.run(self.k_bias, ff_groups, group, .{ self.ff, w.ff1_bias, t * D_FF, @as(u32, D_FF) });
                try l.run(self.k_gelu, ff_groups, group, .{ self.ff, t * D_FF });
            }
            try self.gemm(self.ff, w.ff2, self.o, t, D, D_FF);
            const next = if (i + 1 < N_LAYERS) self.layers[i + 1].norm1 else self.final_norm;
            try l.run(self.k_residual_norm, per_row, group, .{ self.x, self.o, w.ff2_bias, self.y, next.gamma, next.beta, d, EPS });
        }
        try l.wait();
    }

    fn gemm(self: *Model, in: [*]f16, w: Q8, out: [*]f16, m: u32, n: u32, k: u32) !void {
        if (self.m4) |m4|
            return self.lane.run(m4.gemm, .{ n / 64, (m + 63) / 64, 1 }, .{ 128, 1, 1 }, .{ in, w.qs, w.scales, out, self.zero_bias, m, n, k, @as(u32, 0) });
        try self.lane.run(self.k_gemm, .{ n / 32, (m + 31) / 32, 1 }, .{ 128, 1, 1 }, .{ out, in, w.qs, w.scales, m, n, k });
    }

    fn embedNorm(self: *Model, in: []const f32, first_row: usize) void {
        for (0..in.len / D) |r| {
            const x = in[r * D ..][0..D];
            var mean: f32 = 0;
            for (x) |v| mean += v;
            mean /= D;
            var variance: f32 = 0;
            for (x) |v| variance += (v - mean) * (v - mean);
            const inv = 1 / @sqrt(variance / D + EPS);
            for (self.x[(first_row + r) * D ..][0..D], x, self.embed_gamma, self.embed_beta) |*o, v, g, b| o.* = (v - mean) * inv * g + b;
        }
    }

    /// Speaker probabilities, SUB frames per row, for encoder rows
    /// first..first+count of the last `encode`, which produced `total` rows.
    fn head(self: *const Model, a: std.mem.Allocator, first: usize, count: usize, total: usize) ![]Frame {
        // The conv looks one row to each side.
        const lo = first -| 1;
        const hi = @min(total, first + count + 1);
        const enc = try a.alloc(f32, (hi - lo) * D);
        defer a.free(enc);
        for (enc, self.y[lo * D .. hi * D]) |*o, v| o.* = v;
        const p = try a.alloc(f32, (hi - lo) * H);
        defer a.free(p);
        self.proj.apply(enc, p);

        const cols = try a.alloc(f32, count * 3 * H);
        defer a.free(cols);
        for (0..count) |r| for (0..3) |k| {
            const at = first + r + k; // source row + 1
            const inside = at >= 1 and at - 1 < total;
            for (0..H) |c| cols[(r * H + c) * 3 + k] = if (inside) p[(at - 1 - lo) * H + c] else 0;
        };
        const up = try a.alloc(f32, count * SUB * H);
        defer a.free(up);
        self.upsample.apply(cols, up);
        relu(up);
        const hid = try a.alloc(f32, up.len);
        defer a.free(hid);
        self.hidden.apply(up, hid);
        relu(hid);
        const out = try a.alloc(Frame, count * SUB);
        const flat: []f32 = @as([*]f32, @ptrCast(out.ptr))[0 .. out.len * N_SPK];
        self.speakers.apply(hid, flat);
        for (flat) |*v| v.* = 1 / (1 + @exp(-v.*));
        return out;
    }
};

/// One recording: push 16 kHz mono audio, read `probs` (10 ms frames).
pub const Stream = struct {
    m: *Model,
    a: std.mem.Allocator,
    geo: state.Geometry,
    mel: state.Mel,
    st: state.State,
    /// Mel frames from the start of the next chunk.
    pending: std.ArrayList(f32) = .empty,
    probs: std.ArrayList(Frame) = .empty,
    finished: bool = false,

    /// `geo` must fit the geometry the model was loaded with.
    pub fn init(a: std.mem.Allocator, m: *Model, geo: state.Geometry) !Stream {
        try geo.validate();
        if (geo.maxFrames() > m.max_frames) return error.InvalidGeometry;
        return .{
            .m = m,
            .a = a,
            .geo = geo,
            .mel = try state.Mel.init(a, m.mel_basis),
            .st = .{ .geo = geo, .silence = m.silence },
        };
    }

    pub fn deinit(self: *Stream) void {
        self.mel.deinit(self.a);
        self.st.deinit(self.a);
        self.pending.deinit(self.a);
        self.probs.deinit(self.a);
    }

    /// Adds audio and runs every chunk whose right context is complete.
    pub fn push(self: *Stream, pcm: []const f32) !void {
        std.debug.assert(!self.finished);
        try self.mel.push(self.a, pcm, &self.pending);
        const hop = self.geo.chunk * SUB;
        while (self.pending.items.len / N_MELS >= hop + self.geo.right * SUB)
            try self.step(hop, self.geo.right * SUB);
    }

    /// Runs what is left, with as much right context as exists.
    pub fn finish(self: *Stream) !void {
        if (self.finished) return;
        self.finished = true;
        try self.mel.finish(self.a, &self.pending);
        while (self.pending.items.len > 0) {
            const have = self.pending.items.len / N_MELS;
            const core = @min(have, self.geo.chunk * SUB);
            try self.step(core, @min(have - core, self.geo.right * SUB));
        }
    }

    /// `core` new mel frames followed by `right` frames of look-ahead.
    fn step(self: *Stream, core: usize, right: usize) !void {
        const a = self.a;
        const embs = try self.m.embed(a, self.pending.items[0 .. (core + right) * N_MELS]);
        defer a.free(embs);
        const total = try self.m.encode(self.st.embs.items, embs);
        const prefix = self.st.frames();
        const rows = embs.len / D - (right + SUB - 1) / SUB;

        const all = self.st.needsStatePreds(rows);
        const first = if (all) 0 else prefix;
        const fine = try self.m.head(a, first, prefix + rows - first, total);
        defer a.free(fine);
        try self.probs.appendSlice(a, fine[(prefix - first) * SUB ..][0..core]);

        const coarse = try a.alloc(Frame, fine.len / SUB);
        defer a.free(coarse);
        for (coarse, 0..) |*c, r| {
            c.* = @splat(0);
            for (fine[r * SUB ..][0..SUB]) |p| for (c, p) |*o, v| {
                o.* += v / SUB;
            };
        }
        try self.st.update(a, embs[0 .. rows * D], coarse);
        try self.pending.replaceRange(a, 0, core * N_MELS, &.{});
    }
};

const Loader = struct {
    file: gguf.File,
    a: std.mem.Allocator,

    /// The tensor as f32, whatever its type in the file.
    fn floats(self: Loader, name: []const u8, t: gguf.Type, ne: []const u64) ![]f32 {
        const src = try self.file.get(name, t, ne);
        const out = try self.a.alloc(f32, src.count());
        toFloats(src, out);
        return out;
    }
    fn linear(self: Loader, comptime name: []const u8, t: gguf.Type, n_in: usize, n_out: usize) !Linear {
        return .{
            .w = try self.floats(name ++ ".weight", t, &.{ n_in, n_out }),
            .b = try self.floats(name ++ ".bias", .f32, &.{n_out}),
            .n_in = n_in,
        };
    }
    fn find(self: Loader, prefix: []const u8, name: []const u8, t: gguf.Type, ne: []const u64) !gguf.Tensor {
        var buf: [96]u8 = undefined;
        return self.file.get(try std.fmt.bufPrint(&buf, "{s}{s}", .{ prefix, name }), t, ne);
    }
    fn gpuVec(self: Loader, prefix: []const u8, name: []const u8, n: usize) ![*]f32 {
        const out = try mtl.allocSlice(f32, n);
        toFloats(try self.find(prefix, name, .f32, &.{n}), out);
        return out.ptr;
    }
    fn gpuNorm(self: Loader, prefix: []const u8, comptime name: []const u8) !Norm {
        return .{ .gamma = try self.gpuVec(prefix, name ++ ".weight", D), .beta = try self.gpuVec(prefix, name ++ ".bias", D) };
    }
    /// GGUF interleaves each scale with its 32 weights; the kernel wants them apart.
    fn gpuQ8(self: Loader, prefix: []const u8, name: []const u8, n_in: usize, n_out: usize) !Q8 {
        const src = try self.find(prefix, name, .q8_0, &.{ n_in, n_out });
        const qs = try mtl.allocSlice(i8, n_in * n_out);
        const scales = try mtl.allocSlice(f16, n_in * n_out / 32);
        for (scales, 0..) |*s, i| {
            const block = src.bytes[i * 34 ..][0..34];
            s.* = @bitCast(std.mem.readInt(u16, block[0..2], .little));
            @memcpy(qs[i * 32 ..][0..32], @as(*const [32]i8, @ptrCast(block[2..])));
        }
        return .{ .qs = qs.ptr, .scales = scales.ptr };
    }
};

fn toFloats(t: gguf.Tensor, out: []f32) void {
    switch (t.type) {
        .f32 => for (out, 0..) |*o, i| {
            o.* = @bitCast(std.mem.readInt(u32, t.bytes[i * 4 ..][0..4], .little));
        },
        .f16 => for (out, 0..) |*o, i| {
            o.* = @as(f16, @bitCast(std.mem.readInt(u16, t.bytes[i * 2 ..][0..2], .little)));
        },
        .q8_0 => for (out, 0..) |*o, i| {
            const block = t.bytes[i / 32 * 34 ..][0..34];
            const scale: f16 = @bitCast(std.mem.readInt(u16, block[0..2], .little));
            o.* = @as(f32, scale) * @as(f32, @floatFromInt(@as(i8, @bitCast(block[2 + i % 32]))));
        },
        else => unreachable, // the parser rejects other types
    }
}
