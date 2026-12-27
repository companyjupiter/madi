//! Runs the Whisper encoder on the graphics chip when that is faster than the
//! CPU, and the live speaker model beside it, which has the same layers with
//! rotary positions. Weights stay on the chip, so one window costs one upload
//! and one read.
//!
//! Integrated and external chips take the same path but qualify differently:
//! an integrated chip borrows system memory, an external one must hold the model
//! in its own. Every candidate then encodes one real layer. It has to agree with
//! the CPU and beat it, whatever its maker or driver. `device.h` is the only
//! part that knows the graphics API.
const std = @import("std");
const builtin = @import("builtin");
const whisper = @import("whisper");
const enc = whisper.encoder;
const host = whisper.host;
const speaker = whisper.nemotron;
const cpu = whisper.cpu;
const D = enc.D;
const MLP = enc.MLP;
const gpa = std.heap.page_allocator;
const shaders = @import("shaders.zig");
const Shape = shaders.Shape;
const shapes = shaders.shapes;
export const madi_encoder_hlsl: [*:0]const u8 = shaders.source;

const Info = extern struct {
    name: [256]u8,
    driver: u64,
    dedicated: u64,
    shared: u64,
    integrated: u32,
};
const Device = opaque {};
const Buffer = opaque {};
const Shader = opaque {};
extern fn madi_gfx_list(out: [*]Info, max: u32) u32;
extern fn madi_gfx_open(index: u32) ?*Device;
extern fn madi_gfx_close(device: *Device) void;
extern fn madi_gfx_compile(entry: [*:0]const u8, shape: *const [4]u32, half: u32, bytes: *u32) ?[*]u8;
extern fn madi_gfx_free(data: *anyopaque) void;
extern fn madi_gfx_shader(device: *Device, code: [*]const u8, bytes: u32) ?*Shader;
extern fn madi_gfx_shader_free(shader: *Shader) void;
extern fn madi_gfx_buffer(device: *Device, bytes: u32, stride: u32, data: ?*const anyopaque) ?*Buffer;
extern fn madi_gfx_buffer_free(buffer: *Buffer) void;
extern fn madi_gfx_write(device: *Device, buffer: *Buffer, data: *const anyopaque, bytes: u32) void;
extern fn madi_gfx_read(device: *Device, buffer: *Buffer, data: *anyopaque, bytes: u32) u32;
extern fn madi_gfx_run(device: *Device, shader: *Shader, args: *const [8]u32, inputs: *const [4]?*Buffer, outputs: *const [2]?*Buffer, x: u32, y: u32) void;
extern fn madi_gfx_flush(device: *Device) void;
extern fn madi_gfx_error() [*:0]const u8;

/// Long enough for the chip to reach its working clock, short enough to repeat.
const SAMPLE_ROWS = 576;
const GiB = 1 << 30;

/// What ships with the engine; the check empties it.
var library: []align(4) const u8 = &shaders.shipped;
var compilations: usize = 0;

/// Compiling can take Windows minutes, so it is only the way out when the
/// shipped bytecode is missing, belongs to another source, or is refused. What
/// was compiled is kept for the next start.
fn compiled(device: *Device, entry: [:0]const u8, shape: Shape) !*Shader {
    const id = (shaders.Shader{ .entry = entry, .shape = shape }).identity();
    if (shaders.find(library, id)) |code| if (madi_gfx_shader(device, code.ptr, @intCast(code.len))) |shader| return shader;
    var buffer: [32]u8 = undefined;
    const name = std.fmt.bufPrint(&buffer, "shader-{x:0>16}.bin", .{id}) catch unreachable;
    var path: [1024]u8 = undefined;
    if (folder(&path, name)) |file| if (host.readFile(u8, gpa, file, 1 << 22)) |code| {
        defer gpa.free(code);
        if (madi_gfx_shader(device, code.ptr, @intCast(code.len))) |shader| return shader;
    } else |_| {};
    var timer = host.Timer.start();
    var bytes: u32 = 0;
    const code = madi_gfx_compile(entry, &shape.size, @intFromBool(shape.half), &bytes) orelse return error.Shader;
    defer madi_gfx_free(code);
    compilations += 1;
    note("compiled {s} {any}{s} in {d:.0} ms\n", .{ entry, shape.size, if (shape.half) " half" else "", ms(timer.read()) });
    save(name, code[0..bytes]);
    return madi_gfx_shader(device, code, bytes) orelse error.Shader;
}

/// Writes `encoder.dxbc` for the source in this executable.
pub fn compileAll(path: []const u8) !void {
    var made: std.ArrayList(u8) = .empty;
    for (shaders.all) |shader| {
        var timer = host.Timer.start();
        var bytes: u32 = 0;
        const code = madi_gfx_compile(shader.entry, &shader.shape.size, @intFromBool(shader.shape.half), &bytes) orelse {
            std.debug.print("{f}: {s}\n", .{ shader, madi_gfx_error() });
            return error.Shader;
        };
        defer madi_gfx_free(code);
        std.debug.print("{f}: {d} bytes in {d:.0} ms\n", .{ shader, bytes, ms(timer.read()) });
        try shaders.append(&made, gpa, shader.identity(), code[0..bytes]);
    }
    const file = try host.createFile(path);
    defer file.close(host.process.io);
    try file.writeStreamingAll(host.process.io, made.items);
}

const Weights = struct { q: *Buffer, scales: *Buffer, params: *Buffer };
const Scratch = struct { x: *Buffer, ln: *Buffer, qkv: *Buffer, ao: *Buffer, mo: *Buffer, mh: *Buffer };
/// Layers on the chip: `d` wide, heads of 64, MLP of 4 `d`.
const Network = struct {
    d: u32 = D,
    layers: [@max(enc.ENL, speaker.N_LAYERS)]Weights = undefined,
    loaded: usize = 0,
    /// Cosines and sines for every row, when positions are rotary.
    rotary: ?*Buffer = null,
};

const Encoder = struct {
    device: *Device,
    gemm: *Shader,
    norm: *Shader,
    attention: *Shader,
    rope: ?*Shader = null,
    shape: Shape,
    words: Network = .{},
    speakers: Network = .{ .d = speaker.state.D },
    scratch: ?Scratch = null,

    fn open(index: u32) !Encoder {
        const device = madi_gfx_open(index) orelse return error.Device;
        errdefer madi_gfx_close(device);
        const norm = try compiled(device, "norm", shapes[0]);
        errdefer madi_gfx_shader_free(norm);
        const attention = try compiled(device, "attention", shapes[0]);
        errdefer madi_gfx_shader_free(attention);
        const gemm = try compiled(device, "gemm", shapes[0]);
        return .{ .device = device, .gemm = gemm, .norm = norm, .attention = attention, .shape = shapes[0] };
    }
    fn close(s: *Encoder) void {
        s.unload(&s.words);
        s.unload(&s.speakers);
        if (s.scratch) |t| for ([_]*Buffer{ t.x, t.ln, t.qkv, t.ao, t.mo, t.mh }) |b| madi_gfx_buffer_free(b);
        for ([_]*Shader{ s.gemm, s.norm, s.attention }) |shader| madi_gfx_shader_free(shader);
        if (s.rope) |shader| madi_gfx_shader_free(shader);
        madi_gfx_close(s.device);
    }
    fn use(s: *Encoder, shape: Shape) !void {
        const next = try compiled(s.device, "gemm", shape);
        madi_gfx_shader_free(s.gemm);
        s.gemm = next;
        s.shape = shape;
    }
    fn unload(_: *Encoder, net: *Network) void {
        for (net.layers[0..net.loaded]) |l| for ([_]*Buffer{ l.q, l.scales, l.params }) |b| madi_gfx_buffer_free(b);
        net.loaded = 0;
        if (net.rotary) |b| madi_gfx_buffer_free(b);
        net.rotary = null;
    }
    fn buffer(s: *Encoder, bytes: usize, stride: u32, data: ?*const anyopaque) !*Buffer {
        return madi_gfx_buffer(s.device, @intCast(bytes), stride, data) orelse error.Memory;
    }

    /// Joins the projections of a layer. `gemm` finds each by its offset.
    fn load(s: *Encoder, net: *Network, layers: []const enc.Layer, lnp_w: [*]const f32, lnp_b: [*]const f32, span: ?Span) !void {
        const d: usize = net.d;
        const q = try gpa.alloc(i8, Q_SQUARES * d * d);
        defer gpa.free(q);
        const scales = try gpa.alloc(f16, q.len / 32);
        defer gpa.free(scales);
        const params = try gpa.alloc(f32, P_ROWS * d);
        defer gpa.free(params);
        while (net.loaded < layers.len) {
            const l = layers[net.loaded];
            var at: usize = 0;
            for ([_]?enc.Q8{ l.qkv_w, l.o_w, l.m0_w, l.m2_w }, [_]usize{ 3, 1, 4, 4 }) |weight, squares| {
                const w = weight orelse return error.Weights;
                const n = squares * d * d;
                @memcpy(q[at..][0..n], w.qs[0..n]);
                @memcpy(scales[at / 32 ..][0 .. n / 32], w.scales[0 .. n / 32]);
                at += n;
            }
            at = 0;
            // The norm that follows this layer belongs to the next one.
            const next = net.loaded + 1;
            const after = if (next < layers.len) .{ layers[next].aln_w, layers[next].aln_b } else .{ lnp_w, lnp_b };
            for ([_][*]const f32{ l.aln_w, l.aln_b, l.q_b, l.k_b, l.v_b, l.o_b, l.mln_w, l.mln_b, l.m0_b, l.m2_b, after[0], after[1] }, [_]usize{ 1, 1, 1, 1, 1, 1, 1, 1, 4, 1, 1, 1 }) |values, squares| {
                @memcpy(params[at..][0 .. squares * d], values[0 .. squares * d]);
                at += squares * d;
            }
            const a = try s.buffer(q.len, 16, q.ptr);
            errdefer madi_gfx_buffer_free(a);
            const b = try s.buffer(scales.len * 2, 4, scales.ptr);
            errdefer madi_gfx_buffer_free(b);
            net.layers[net.loaded] = .{ .q = a, .scales = b, .params = try s.buffer(params.len * 4, 16, params.ptr) };
            net.loaded += 1;
            if (span) |part| part.reached(net.loaded, layers.len);
        }
    }
    /// The speaker model differs in width, positions and the lack of a bias
    /// for queries, keys and values.
    fn loadSpeakers(s: *Encoder, model: *const speaker.Model) !void {
        const none: [speaker.state.D]f32 = @splat(0);
        const zero = @constCast(&none);
        var layers: [speaker.N_LAYERS]enc.Layer = undefined;
        for (&layers, &model.layers) |*to, l| to.* = .{
            .aln_w = l.norm1.gamma, .aln_b = l.norm1.beta,
            .qkv_w = .{ .qs = l.qkv.qs, .scales = l.qkv.scales },
            .q_b = zero, .k_b = zero, .v_b = zero,
            .o_w = .{ .qs = l.out.qs, .scales = l.out.scales }, .o_b = l.out_bias,
            .mln_w = l.norm2.gamma, .mln_b = l.norm2.beta,
            .m0_w = .{ .qs = l.ff1.qs, .scales = l.ff1.scales }, .m0_b = l.ff1_bias,
            .m2_w = .{ .qs = l.ff2.qs, .scales = l.ff2.scales }, .m2_b = l.ff2_bias,
        };
        const table = try gpa.alloc([2][32]f32, model.max_frames);
        defer gpa.free(table);
        for (table, 0..) |*row, t| for (0..32) |j| {
            row[0][j] = model.rot[t * 32 + j][0];
            row[1][j] = model.rot[t * 32 + j][1];
        };
        s.rope = try compiled(s.device, "rope", shapes[0]);
        s.speakers.rotary = try s.buffer(table.len * 256, 16, table.ptr);
        try s.load(&s.speakers, &layers, model.final_norm.gamma, model.final_norm.beta, LOADING_SPEAKERS);
    }
    fn reserve(s: *Encoder) !Scratch {
        if (s.scratch) |ready| return ready;
        const row = enc.ENC_SEQ * D * 4;
        const t: Scratch = .{
            .x = try s.buffer(row, 16, null),
            .ln = try s.buffer(row, 16, null),
            .qkv = try s.buffer(3 * row, 16, null),
            .ao = try s.buffer(row, 16, null),
            .mo = try s.buffer(row, 16, null),
            .mh = try s.buffer(4 * row, 16, null),
        };
        s.scratch = t;
        return t;
    }

    /// Offsets of `load`, in the units of the shader.
    const P = struct {
        const aln = 0;
        const qkv = 2;
        const o = 5;
        const mln = 6;
        const m0 = 8;
        const m2 = 12;
        const next = 13;
    };
    fn run(s: *Encoder, net: *const Network, x: [*]const f32, seq: u32, out: [*]f32) !void {
        const t = try s.reserve();
        const d = net.d;
        madi_gfx_write(s.device, t.x, x, seq * d * 4);
        s.normalize(t, null, net.layers[0], seq, d, 0, P.aln);
        for (net.layers[0..net.loaded]) |l| {
            s.multiply(t.ln, l, t.qkv, seq, 3 * d, d, d, 0, P.qkv, 1);
            if (net.rotary) |table| madi_gfx_run(s.device, s.rope.?, &.{ seq, d, 0, 0, 0, 0, 0, 0 }, &.{ table, null, null, null }, &.{ t.qkv, null }, d / 256, seq);
            madi_gfx_run(s.device, s.attention, &.{ seq, d, 0, 0, 0, 0, 0, 0 }, &.{ t.qkv, null, null, null }, &.{ t.ao, null }, d / 64, (seq + 31) / 32);
            s.multiply(t.ao, l, t.mo, seq, d, d, d, 3, 0, 0);
            s.normalize(t, t.mo, l, seq, d, P.o, P.mln);
            s.multiply(t.ln, l, t.mh, seq, 4 * d, d, d, 4, P.m0, 3);
            s.multiply(t.mh, l, t.mo, seq, d, 4 * d, d, 8, 0, 0);
            s.normalize(t, t.mo, l, seq, d, P.m2, P.next);
            // Hands work over in small pieces, so the screen stays responsive.
            madi_gfx_flush(s.device);
        }
        if (madi_gfx_read(s.device, t.ln, out, seq * d * 4) == 0) return error.Lost;
    }
    fn multiply(s: *Encoder, in: *Buffer, l: Weights, out: *Buffer, m: u32, n: u32, k: u32, d: u32, square: u32, bias: u32, flags: u32) void {
        const g = s.shape.size;
        const rows = g[0] * g[2];
        const cols = g[1] * g[3] * 4;
        const at = square * d * d;
        madi_gfx_run(s.device, s.gemm, &.{ m, n, k, at / 16, at / 32, bias * d / 4, flags, 0 }, &.{ in, l.params, l.q, l.scales }, &.{ out, null }, (n + cols - 1) / cols, (m + rows - 1) / rows);
    }
    fn normalize(s: *Encoder, t: Scratch, add: ?*Buffer, l: Weights, seq: u32, d: u32, bias: u32, gain: u32) void {
        madi_gfx_run(s.device, s.norm, &.{ seq, d, 0, 0, bias * d / 4, gain * d / 4, @intFromBool(add != null), 0 }, &.{ add orelse t.mo, l.params, null, null }, &.{ t.x, t.ln }, @min(seq, 1024), (seq + 1023) / 1024);
    }
};
const Q_SQUARES = 12; // weights of a layer, in d x d
const P_ROWS = 15; // biases and norms of a layer, in d

var active: ?Encoder = null;
var windows: usize = 0;
var spent: u64 = 0; // nanoseconds in those windows
var spent_rows: u64 = 0; // encoder rows in those windows
var fastest_row: f64 = std.math.inf(f64); // nanoseconds a row, best and worst window
var slowest_row: f64 = 0;
/// Written by the meeting and by `refine`, which measures beside it.
var report: std.ArrayList(u8) = .empty;
var report_lock: std.Io.Mutex = .init;

fn note(comptime format: []const u8, args: anytype) void {
    report_lock.lockUncancelable(host.process.io);
    defer report_lock.unlock(host.process.io);
    report.print(gpa, format, args) catch {};
}
fn saveReport() void {
    report_lock.lockUncancelable(host.process.io);
    defer report_lock.unlock(host.process.io);
    save("graphics.txt", report.items);
}

/// Mean difference from the CPU, relative to the mean value.
fn apart(expected: anytype, result: []const f32) f64 {
    var off: f64 = 0;
    var size: f64 = 0;
    for (expected, result) |a, b| {
        off += @abs(a - b);
        size += @abs(a);
    }
    return off / size;
}

/// A part of the preparation, in percent of all of it.
const Span = struct {
    from: usize,
    to: usize,
    /// Tells the app, which draws a gauge. It watches the file it named.
    fn reached(s: Span, done: usize, all: usize) void {
        const file = host.createFile(host.getenv("MADI_GRAPHICS_PROGRESS") orelse return) catch return;
        defer file.close(host.process.io);
        var text: [20]u8 = undefined;
        const percent = s.from + (s.to - s.from) * done / all;
        file.writeStreamingAll(host.process.io, std.fmt.bufPrint(&text, "{d}", .{percent}) catch unreachable) catch {};
    }
};
const MEASURING: Span = .{ .from = 5, .to = 70 };
const LOADING: Span = .{ .from = 70, .to = 85 };
const LOADING_SPEAKERS: Span = .{ .from = 85, .to = 99 };
/// Also when the CPU keeps the work: there is nothing left to wait for.
const FINISHED: Span = .{ .from = 0, .to = 100 };

const Sample = struct {
    x: []f32,
    expected: []f32,
    result: []f32,
    cpu_ns: u64,

    fn init(kernels: enc.Kernels, layer: []const enc.Layer, lnp_w: [*]f32, lnp_b: [*]f32) !Sample {
        const n = SAMPLE_ROWS * D;
        const s: Sample = .{ .x = try gpa.alloc(f32, n), .expected = try gpa.alloc(f32, n), .result = try gpa.alloc(f32, n), .cpu_ns = 0 };
        var random = std.Random.DefaultPrng.init(107);
        const work = try gpa.alloc(f32, n);
        defer gpa.free(work);
        const half = try gpa.alloc(f16, 11 * n);
        defer gpa.free(half);
        const scratch: enc.Scratch = .{ .x_ln = half.ptr, .qkv = half.ptr + n, .ao = half.ptr + 4 * n, .mo = half.ptr + 5 * n, .mh = half.ptr + 6 * n, .wdq = undefined, .wdq2 = undefined };
        const out = half.ptr + 10 * n;
        for (s.x) |*v| v.* = random.random().floatNorm(f32);
        // The chip multiplies floats, so it is held against floats. The time to
        // beat is that of the 8-bit product, which rounds more.
        @memcpy(work, s.x);
        cpu.exact = true;
        defer cpu.exact = false;
        try enc.forwardCpu(kernels, layer, lnp_w, lnp_b, work.ptr, out, s.expected.ptr, scratch, 1, SAMPLE_ROWS);
        cpu.exact = false;
        var best: u64 = std.math.maxInt(u64);
        for (0..4) |_| {
            @memcpy(work, s.x);
            var timer = host.Timer.start();
            try enc.forwardCpu(kernels, layer, lnp_w, lnp_b, work.ptr, out, s.result.ptr, scratch, 1, SAMPLE_ROWS);
            best = @min(best, timer.read());
        }
        var copy = s;
        copy.cpu_ns = best;
        return copy;
    }
    fn deinit(s: Sample) void {
        for ([_][]f32{ s.x, s.expected, s.result }) |v| gpa.free(v);
    }
    fn difference(s: Sample) f64 {
        return apart(s.expected, s.result);
    }
    /// Nanoseconds for one layer without the transfers around the 32 layers.
    fn measure(s: Sample, e: *Encoder) !u64 {
        try e.run(&e.words, s.x.ptr, SAMPLE_ROWS, s.result.ptr); // compiles and warms up
        // NaN fails this comparison too.
        if (!(s.difference() < 0.001)) return error.WrongResult;
        var best: u64 = std.math.maxInt(u64);
        for (0..3) |_| {
            var timer = host.Timer.start();
            try e.run(&e.words, s.x.ptr, SAMPLE_ROWS, s.result.ptr);
            best = @min(best, timer.read());
        }
        return best;
    }
};

const Mode = enum { auto, off, integrated, external };
/// Which chips may be tried. The model needs about 0.75 GB beside the display.
fn qualifies(info: Info, mode: Mode) bool {
    const kind: Mode = if (info.integrated != 0) .integrated else .external;
    if (mode != .auto and mode != kind) return false;
    return if (kind == .integrated) info.shared + info.dedicated >= 2 * GiB else info.dedicated >= 3 * GiB / 2;
}

pub const accelerator: enc.Accelerator = .{ .start = start, .encode = encode };

/// True once `active` holds the whole model. Until then the CPU encodes.
var available: std.atomic.Value(bool) = .init(false);
/// Windows the engine has begun, so that a measurement can avoid them.
var begun: std.atomic.Value(u32) = .init(0);
/// The same with the steps of the speaker model, which run in silence too.
var calls: std.atomic.Value(u32) = .init(0);
/// The check lets the slow software renderer win and tries fewer shapes.
var limit_factor: f64 = 1;
var candidates: usize = shapes.len;

/// Returns at once: a meeting must never wait for shaders or measurements.
fn start(kernels: enc.Kernels, layers: []const enc.Layer, lnp_w: [*]f32, lnp_b: [*]f32, speakers: ?*speaker.Model) void {
    if (speakers != null) speaker.accelerator = encodeSpeakers;
    const thread = std.Thread.spawn(.{}, prepare, .{ kernels, layers, lnp_w, lnp_b, speakers }) catch return;
    thread.detach();
}

/// Picks the processor for the encoder. Never fails: the CPU is the fallback.
fn prepare(kernels: enc.Kernels, layers: []const enc.Layer, lnp_w: [*]f32, lnp_b: [*]f32, speakers: ?*speaker.Model) void {
    const mode = std.meta.stringToEnum(Mode, host.getenv("MADI_GRAPHICS") orelse "auto") orelse .auto;
    var timer = host.Timer.start();
    // After a driver took the engine down with it five times, one start skips it.
    const attempts = unfinished("graphics.attempts");
    var contest: Contest = .{ .mode = mode, .layer = layers[0..1], .lnp_w = lnp_w, .lnp_b = lnp_b };
    defer contest.deinit();
    note("CPU: {d} threads, 8-bit product: {s}\n", .{ cpu.describe()[1], cpu.describe()[0] });
    if (mode == .off) {
        note("Graphics are turned off.\n", .{});
    } else if (attempts >= 5) {
        note("Graphics did not finish {d} times and are skipped once.\n", .{attempts});
    } else {
        var text: [4]u8 = undefined;
        save("graphics.attempts", std.fmt.bufPrint(&text, "{d}", .{attempts + 1}) catch unreachable);
        FINISHED.reached(0, 1);
        select(kernels, layers.len, &contest) catch |failure| note("graphics: {s} {s}\n", .{ @errorName(failure), madi_gfx_error() });
    }
    if (active) |*e| {
        e.load(&e.words, layers, lnp_w, lnp_b, LOADING) catch |failure| {
            note("loading the model: {s} {s}\n", .{ @errorName(failure), madi_gfx_error() });
            e.close();
            active = null;
        };
    }
    if (active) |*e| if (speakers) |model| e.loadSpeakers(model) catch |failure| {
        note("loading the speaker model: {s} {s}\n", .{ @errorName(failure), madi_gfx_error() });
        e.unload(&e.speakers);
    };
    if (mode != .off) save("graphics.attempts", "0");
    note("Encoder: {s}. Ready after {d} ms.\n", .{ if (active != null) "graphics chip" else "CPU", timer.read() / std.time.ns_per_ms });
    saveReport();
    if (host.getenv("MADI_GRAPHICS") != null) std.debug.print("{s}", .{report.items});
    const quick = if (active != null and contest.previous == null) contest.chosen else null;
    available.store(active != null, .release);
    FINISHED.reached(1, 1);
    // From here on the meeting owns `active`.
    if (quick) |choice| contest.refine(choice);
}

/// The chips, and one layer that each of them encodes against the CPU.
const Contest = struct {
    mode: Mode,
    layer: []const enc.Layer,
    lnp_w: [*]f32,
    lnp_b: [*]f32,
    list: [8]Info = undefined,
    count: usize = 0,
    sample: ?Sample = null,
    /// Names the chips and their drivers in `graphics.choice`.
    key: std.ArrayList(u8) = .empty,
    /// Chip and shape: what an earlier start found, and what this one took.
    previous: ?[2]i64 = null,
    chosen: ?[2]i64 = null,

    fn deinit(c: *Contest) void {
        if (c.sample) |s| s.deinit();
        c.key.deinit(gpa);
    }
    fn chip(c: *const Contest, index: usize) []const u8 {
        return std.mem.sliceTo(&c.list[index].name, 0);
    }
    /// Null for a chip that may not be tried or does not work.
    fn enter(c: *const Contest, index: usize) ?Encoder {
        if (!qualifies(c.list[index], c.mode)) return null;
        var e = Encoder.open(@intCast(index)) catch |failure| {
            note("{s}: {s} {s}\n", .{ c.chip(index), @errorName(failure), madi_gfx_error() });
            return null;
        };
        e.load(&e.words, c.layer, c.lnp_w, c.lnp_b, null) catch |failure| {
            note("{s}: {s} {s}\n", .{ c.chip(index), @errorName(failure), madi_gfx_error() });
            e.close();
            return null;
        };
        return e;
    }
    /// Milliseconds a layer, or null when the shape does not work on this chip.
    fn time(c: *const Contest, e: *Encoder, index: usize, i: usize) ?f64 {
        var timer = host.Timer.start();
        e.use(shapes[i]) catch {
            note("{s} shape {d}: {s}\n", .{ c.chip(index), i, madi_gfx_error() });
            return null;
        };
        const took = c.sample.?.measure(e) catch |failure| {
            note("{s} shape {d}: {s} (difference {d:.4})\n", .{ c.chip(index), i, @errorName(failure), c.sample.?.difference() });
            return null;
        };
        note("{s} shape {d}{s}: {d:.1} ms a layer, difference {d:.5}, measured in {d:.0} ms\n", .{ c.chip(index), i, if (shapes[i].half) " half" else "", ms(took), c.sample.?.difference(), ms(timer.read()) });
        return ms(took);
    }
    /// Only a chip is remembered. The CPU may have won because a chip was busy
    /// for a moment.
    fn remember(c: *Contest, choice: [2]i64) void {
        c.key.print(gpa, "\n{d} {d}", .{ choice[0], choice[1] }) catch return;
        save("graphics.choice", c.key.items);
        save("graphics.refining", "0");
    }

    /// Finds the fastest shape of all for the next start, while nothing is
    /// transcribed. This start took the first that was good enough, since a
    /// driver can need many seconds to translate each one.
    fn refine(c: *Contest, quick: [2]i64) void {
        // After it took the engine down three times, the quick choice stays.
        const crashes = unfinished("graphics.refining");
        if (crashes >= 3) return c.remember(quick);
        var text: [2][4]u8 = undefined;
        const during = std.fmt.bufPrint(&text[0], "{d}", .{crashes + 1}) catch unreachable;
        const after = std.fmt.bufPrint(&text[1], "{d}", .{crashes}) catch unreachable;
        var best = std.math.inf(f64);
        var chosen = quick;
        for (0..c.count) |index| {
            settle();
            var e = c.enter(index) orelse continue;
            defer e.close();
            for (0..candidates) |i| {
                var took: ?f64 = null;
                while (true) {
                    settle();
                    const before = calls.load(.acquire);
                    save("graphics.refining", during);
                    took = c.time(&e, index, i);
                    save("graphics.refining", after);
                    if (calls.load(.acquire) == before) break;
                }
                if ((took orelse continue) >= best) continue;
                best = took.?;
                chosen = .{ @intCast(index), @intCast(i) };
            }
        }
        note("The next start takes {s} shape {d}.\n", .{ c.chip(@intCast(chosen[0])), chosen[1] });
        c.remember(chosen);
        saveReport();
    }
};
/// Returns once nothing has been transcribed for ten seconds.
fn settle() void {
    const State = struct {
        var seen: u32 = 0;
    };
    var quiet: usize = 10;
    while (true) {
        const now = calls.load(.acquire);
        if (now != State.seen) quiet = 0;
        State.seen = now;
        if (quiet >= 10) return;
        host.process.io.sleep(.fromSeconds(1), .awake) catch {};
        quiet += 1;
    }
}

/// Fills in the contest and leaves the winner in `active`, still without a model.
fn select(kernels: enc.Kernels, layers: usize, c: *Contest) !void {
    c.count = madi_gfx_list(&c.list, c.list.len);
    try c.key.print(gpa, "4 {s}", .{@tagName(c.mode)});
    for (c.list[0..c.count], 0..) |info, index| {
        try c.key.print(gpa, "|{s} {x}", .{ c.chip(index), info.driver });
        note("{s}: {s}, {d} MB own memory, {d} MB shared\n", .{ c.chip(index), if (info.integrated != 0) "integrated" else "external", info.dedicated >> 20, info.shared >> 20 });
    }
    if (c.count == 0) return note("No graphics chip found.\n", .{});
    var remembered: [2048]u8 = undefined;
    c.previous = recall(&remembered, c.key.items);

    // A meeting that starts now would make the CPU look slow.
    c.sample = for (0..60) |_| {
        const before = begun.load(.acquire);
        const s = try Sample.init(kernels, c.layer, c.lnp_w, c.lnp_b);
        if (c.previous != null or begun.load(.acquire) == before) break s;
        s.deinit();
        host.process.io.sleep(.fromSeconds(2), .awake) catch {};
    } else return error.Busy;
    // One layer of 32, so transfers count 32 times too much for the chip.
    const cpu_ms = ms(c.sample.?.cpu_ns);
    MEASURING.reached(0, 1);
    note("CPU: {d:.1} ms a layer\n", .{cpu_ms});
    // A chip that is somewhat slower still wins: it leaves the CPU to the
    // translation, which would slow the encoder more. The window (11 s) must be
    // done in 2 s though, or a meeting would fall behind.
    var best: f64 = limit_factor * @max(cpu_ms, @min(2 * cpu_ms, 2000.0 / @as(f64, @floatFromInt(layers))));
    for (0..c.count) |index| {
        if (c.previous) |choice| if (choice[0] != index) continue;
        defer MEASURING.reached(2 * index + 2, 2 * c.count);
        var e = c.enter(index) orelse continue;
        MEASURING.reached(2 * index + 1, 2 * c.count);
        const i = for (0..candidates) |i| {
            if (c.previous) |choice| if (choice[1] != i) continue;
            const took = c.time(&e, index, i) orelse continue;
            if (took >= best and c.previous == null) continue;
            best = took;
            break i;
        } else {
            e.close();
            continue;
        };
        e.unload(&e.words);
        if (active) |*other| other.close();
        active = e;
        c.chosen = .{ @intCast(index), @intCast(i) };
    }
    // A driver that stopped working must not disable graphics for good.
    if (c.previous != null and active == null) save("graphics.choice", "");
}
fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}

/// Encodes one window. False means the caller has to use the CPU.
fn encode(x: [*]const f32, seq: u32, out_f16: [*]f16, out: [*]f32) bool {
    _ = calls.fetchAdd(1, .acq_rel);
    const count = begun.fetchAdd(1, .acq_rel) + 1;
    if (!available.load(.acquire)) return false;
    const e = if (active) |*value| value else return false;
    var timer = host.Timer.start();
    e.run(&e.words, x, seq, out) catch |failure| return lost(failure);
    for (0..seq * D) |i| out_f16[i] = @floatCast(out[i]);
    const took = timer.read();
    windows += 1;
    spent += took;
    spent_rows += seq;
    const row = @as(f64, @floatFromInt(took)) / @as(f64, @floatFromInt(seq));
    fastest_row = @min(fastest_row, row);
    slowest_row = @max(slowest_row, row);
    if (windows == 1 or windows % 16 == 0) publish(count);
    return true;
}
fn lost(failure: anyerror) bool {
    note("After {d} windows: {s} {s}. Continuing on the CPU.\n", .{ windows, @errorName(failure), madi_gfx_error() });
    saveReport();
    if (active) |*e| e.close();
    active = null;
    return false;
}
/// The report shows whether the chip really does the work, and how fast. A layer
/// time far above the one measured at the start means that something else, such
/// as the translation, took the memory or the power.
fn publish(count: u32) void {
    report_lock.lockUncancelable(host.process.io);
    defer report_lock.unlock(host.process.io);
    const length = report.items.len;
    defer report.shrinkRetainingCapacity(length);
    const layer = @as(f64, SAMPLE_ROWS) / enc.ENL / std.time.ns_per_ms;
    if (windows > 0) report.print(gpa, "{d} of {d} windows on the graphics chip, {d:.0} ms each for {d} rows. A layer took {d:.1} to {d:.1} ms.\n", .{ windows, count, ms(spent) / @as(f64, @floatFromInt(windows)), spent_rows / windows, fastest_row * layer, slowest_row * layer }) catch {};
    if (steps > 0) report.print(gpa, "Speakers: {d} steps on the graphics chip, {d:.0} ms each.\n", .{ steps, ms(steps_ns) / @as(f64, @floatFromInt(steps)) }) catch {};
    save("graphics.txt", report.items);
}

/// The first step of the speaker model runs on both processors. The CPU's
/// result is still in `y` when the next step comes, and decides.
const Trial = union(enum) { waiting, ran: []f32, accepted, rejected };
var trial: Trial = .waiting;
var steps: usize = 0;
var steps_ns: u64 = 0; // nanoseconds in those steps

fn encodeSpeakers(x: [*]const f32, seq: u32, y: [*]f16) bool {
    _ = calls.fetchAdd(1, .acq_rel);
    if (!available.load(.acquire)) return false;
    const e = if (active) |*value| value else return false;
    if (e.speakers.loaded == 0 or trial == .rejected) return false;
    if (trial == .ran) {
        const mine = trial.ran;
        defer gpa.free(mine);
        const off = apart(y[0..mine.len], mine);
        // Over all layers the 8-bit product of the CPU alone is about 1% off.
        const agrees = off < 0.05; // NaN fails this comparison too
        trial = if (agrees) .accepted else .rejected;
        note("Speakers: {s}, difference {d:.4}.\n", .{ if (agrees) "graphics chip" else "CPU", off });
        saveReport();
        if (!agrees) return false;
    }
    const d = e.speakers.d;
    const out = gpa.alloc(f32, seq * d) catch return false;
    var timer = host.Timer.start();
    e.run(&e.speakers, x, seq, out.ptr) catch |failure| {
        gpa.free(out);
        return lost(failure);
    };
    if (trial == .waiting) {
        trial = .{ .ran = out };
        return false;
    }
    defer gpa.free(out);
    for (out, y[0..out.len]) |v, *o| o.* = @floatCast(v);
    steps += 1;
    steps_ns += timer.read();
    return true;
}

/// Rows for the check of the speaker model: no multiple of a tile or a group.
const SPEAKER_ROWS = 101;

/// A speaker model of invented weights and its input, with the CPU's result in `y`.
fn inventSpeakers(r: std.Random, q: []i8, values: [*]f32) !*speaker.Model {
    const d = speaker.state.D;
    const size = Q_SQUARES * d * d;
    const m = try gpa.create(speaker.Model);
    try m.reserve(SPEAKER_ROWS);
    const scales = try gpa.alloc(f16, size / 32);
    // Large queries and keys, so that wrong positions show in the result.
    for (scales, 0..) |*v, i| v.* = @floatCast(0.0002 * (1 + r.float(f32)) * @as(f32, if (i < 2 * d * d / 32) 10 else 1));
    for (&m.layers, 0..) |*l, i| {
        const w = q[i % (q.len / size) * size ..].ptr;
        const s = scales.ptr;
        const v = values + i * 16;
        l.* = .{
            .norm1 = .{ .gamma = v, .beta = v + 16 },
            .qkv = .{ .qs = w, .scales = s },
            .out = .{ .qs = w + 3 * d * d, .scales = s + 3 * d * d / 32 }, .out_bias = v + 32,
            .norm2 = .{ .gamma = v + 48, .beta = v + 64 },
            .ff1 = .{ .qs = w + 4 * d * d, .scales = s + 4 * d * d / 32 }, .ff1_bias = v + 80,
            .ff2 = .{ .qs = w + 8 * d * d, .scales = s + 8 * d * d / 32 }, .ff2_bias = v + 96,
        };
    }
    m.final_norm = .{ .gamma = values + 7, .beta = values + 9 };
    return m;
}

/// Encodes one invented layer and an invented speaker model on every chip in
/// every shape and compares them with the CPU. Needs no model, so it also runs
/// on Windows' software renderer.
pub fn check() !void {
    var random = std.Random.DefaultPrng.init(29);
    const r = random.random();
    const q = try gpa.alloc(i8, Q_SQUARES * D * D);
    for (q) |*v| v.* = r.intRangeAtMost(i8, -127, 127);
    const scales = try gpa.alloc(f16, q.len / 32);
    // Large queries and keys, so that a wrong softmax shows in the result.
    for (scales, 0..) |*v, i| v.* = @floatCast(0.0002 * (1 + r.float(f32)) * @as(f32, if (i < 2 * D * D / 32) 5 else 1));
    const values = try gpa.alloc(f32, MLP);
    for (values) |*v| v.* = 0.1 + 0.2 * r.float(f32);
    const v = values.ptr;
    const at = struct {
        fn at(weights: []i8, s: []f16, square: usize) enc.Q8 {
            return .{ .qs = weights.ptr + square * D * D, .scales = s.ptr + square * D * D / 32 };
        }
    }.at;
    const layers = [_]enc.Layer{.{
        .aln_w = v, .aln_b = v + 7 * 16, .qkv_w = at(q, scales, 0), .q_b = v, .k_b = v + 16, .v_b = v + 32,
        .o_w = at(q, scales, 3), .o_b = v + 48, .mln_w = v + 64, .mln_b = v + 80,
        .m0_w = at(q, scales, 4), .m0_b = v, .m2_w = at(q, scales, 8), .m2_b = v + 96,
    }};
    const sample = try Sample.init(try enc.Kernels.load(), &layers, v + 128, v + 144);
    const speakers = try inventSpeakers(r, q, v);
    const n = SPEAKER_ROWS * speaker.state.D;
    const voices = try gpa.alloc(f32, n);
    for (voices) |*x| x.* = r.floatNorm(f32);
    @memcpy(speakers.x[0..n], voices);
    cpu.exact = true;
    try speakers.layersOn(SPEAKER_ROWS);
    cpu.exact = false;
    const heard = try gpa.alloc(f32, n);
    var list: [8]Info = undefined;
    const count = madi_gfx_list(&list, list.len);
    var failures: usize = @intFromBool(count == 0);
    for (list[0..count], 0..) |info, index| {
        const name = std.mem.sliceTo(&info.name, 0);
        var e = Encoder.open(@intCast(index)) catch |failure| {
            std.debug.print("{s}: {s} {s}\n", .{ name, @errorName(failure), madi_gfx_error() });
            failures += 1;
            continue;
        };
        defer e.close();
        try e.load(&e.words, &layers, v + 128, v + 144, null);
        e.loadSpeakers(speakers) catch |failure| {
            std.debug.print("{s} speakers: {s} {s}\n", .{ name, @errorName(failure), madi_gfx_error() });
            failures += 1;
            continue;
        };
        for (shapes, 0..) |shape, i| {
            const time = if (e.use(shape)) |_| sample.measure(&e) else |failure| failure;
            if (time) |ns| {
                std.debug.print("{s} shape {d}: difference {d:.5}, {d:.1} ms (CPU {d:.1} ms)\n", .{ name, i, sample.difference(), ms(ns), ms(sample.cpu_ns) });
            } else |failure| {
                std.debug.print("{s} shape {d}: {s}, difference {d:.5} {s}\n", .{ name, i, @errorName(failure), sample.difference(), madi_gfx_error() });
                // Half precision is optional; `start` skips it the same way.
                if (!shape.half) failures += 1;
                continue;
            }
            var timer = host.Timer.start();
            try e.run(&e.speakers, voices.ptr, SPEAKER_ROWS, heard.ptr);
            const off = apart(speakers.y[0..n], heard);
            const agrees = off < 0.001; // NaN fails this comparison too
            std.debug.print("{s} shape {d}, speakers: {s}, difference {d:.5}, {d:.1} ms\n", .{ name, i, if (agrees) "ok" else "wrong result", off, ms(timer.read()) });
            if (!agrees and !shape.half) failures += 1;
        }
    }
    rehearse(try enc.Kernels.load(), &layers, v + 128, v + 144, sample) catch |failure| {
        std.debug.print("starting: {s} {s}\n", .{ @errorName(failure), madi_gfx_error() });
        failures += 1;
    };
    // A first start must not compile, and has to when nothing fitting ships.
    std.debug.print("{d} shaders compiled\n", .{compilations});
    if (compilations != 0) failures += 1;
    library = &.{};
    if (madi_gfx_open(0)) |device| {
        defer madi_gfx_close(device);
        if (compiled(device, "rope", shapes[0])) |shader| madi_gfx_shader_free(shader) else |_| {
            std.debug.print("compiling rope: {s}\n", .{madi_gfx_error()});
            failures += 1;
        }
    }
    std.debug.print("{d} chips, {d} failures\n", .{ count, failures });
    if (failures != 0) return error.GraphicsCheckFailed;
}

/// The first start and the one after it, as the app sees them.
fn rehearse(kernels: enc.Kernels, layers: []const enc.Layer, lnp_w: [*]f32, lnp_b: [*]f32, sample: Sample) !void {
    home = "Madi" ++ std.fs.path.sep_str ++ "check";
    limit_factor = std.math.inf(f64);
    candidates = 2;
    for ([_][]const u8{ "graphics.choice", "graphics.attempts", "graphics.refining" }) |name| save(name, "");
    const half = try gpa.alloc(f16, sample.x.len);
    defer gpa.free(half);
    var key: [2048]u8 = undefined;
    for (0..2) |turn| {
        report.clearRetainingCapacity();
        prepare(kernels, layers, lnp_w, lnp_b, null); // returns after `refine`
        std.debug.print("start {d}:\n{s}", .{ turn + 1, report.items });
        const refined = std.mem.indexOf(u8, report.items, "The next start takes") != null;
        if (refined != (turn == 0)) return error.WrongShapesMeasured;
        const chosen = if (host.readFile(u8, gpa, folder(&key, "graphics.choice") orelse return error.NoFolder, key.len)) |text| text.len else |_| 0;
        if (chosen == 0) return error.NothingRemembered;
        if (!encode(sample.x.ptr, SAMPLE_ROWS, half.ptr, sample.result.ptr)) return error.NotOnTheChip;
        if (!(sample.difference() < 0.001)) return error.WrongResult;
        available.store(false, .release);
        active.?.close();
        active = null;
    }
}

/// Below the user's application data. The check uses one of its own.
var home: []const u8 = "Madi";
fn folder(buffer: []u8, name: []const u8) ?[]const u8 {
    const root = host.getenv(if (builtin.os.tag == .windows) "LOCALAPPDATA" else "MADI_GRAPHICS_DIR") orelse return null;
    const separator = std.fs.path.sep_str;
    const directory = std.fmt.bufPrint(buffer, "{s}" ++ separator ++ "{s}", .{ root, home }) catch return null;
    std.Io.Dir.cwd().createDirPath(host.process.io, directory) catch {};
    return std.fmt.bufPrint(buffer, "{s}" ++ separator ++ "{s}" ++ separator ++ "{s}", .{ root, home, name }) catch null;
}
/// Reports and remembered choices never interrupt a transcription.
fn save(name: []const u8, text: []const u8) void {
    var path: [1024]u8 = undefined;
    const file = host.createFile(folder(&path, name) orelse return) catch return;
    defer file.close(host.process.io);
    file.writeStreamingAll(host.process.io, text) catch {};
}
fn unfinished(name: []const u8) u32 {
    var path: [1024]u8 = undefined;
    const text = host.readFile(u8, gpa, folder(&path, name) orelse return 0, 16) catch return 0;
    defer gpa.free(text);
    return std.fmt.parseInt(u32, text, 10) catch 0;
}
fn recall(buffer: []u8, key: []const u8) ?[2]i64 {
    var path: [1024]u8 = undefined;
    const text = host.readFile(u8, gpa, folder(&path, "graphics.choice") orelse return null, buffer.len) catch return null;
    defer gpa.free(text);
    var lines = std.mem.splitScalar(u8, text, '\n');
    if (!std.mem.eql(u8, lines.next() orelse return null, key)) return null;
    var numbers = std.mem.splitScalar(u8, lines.next() orelse return null, ' ');
    const index = std.fmt.parseInt(i64, numbers.next() orelse return null, 10) catch return null;
    const shape = std.fmt.parseInt(i64, numbers.next() orelse return null, 10) catch return null;
    return .{ index, shape };
}
