// diar_nemotron_state.zig — CPU side of Nemotron 3 Diarization: streaming
// log-mel, speaker cache + FIFO (AOSC), and probability → segment conversion.
// No GPU and no I/O, so `zig test` covers it.
//
// Behaviour follows NVIDIA NeMo-Speech.cpp v0.4.0 (Apache-2.0):
// src/asr/features/fe.cpp, src/asr/diar/{aosc_state,diar_pipeline}.cpp.
const std = @import("std");

pub const N_SPK = 8;
pub const D = 512; // encoder width = cached embedding width
pub const N_MELS = 128;
pub const SUB = 8; // mel frames per encoder frame (80 ms)
pub const SEC_PER_FRAME = 0.01; // output frames follow the mel hop

const HOP = 160;
const N_FFT = 512;
const N_BINS = N_FFT / 2 + 1;
const WIN = 400;
const WIN_OFF = (N_FFT - WIN) / 2;
const PREEMPH: f32 = 0.97;
const LOG_GUARD: f32 = 5.960464477539063e-08; // 2^-24

/// Streaming geometry in 80 ms encoder frames. The default is NVIDIA's 1.04 s
/// configuration (chunk + right context).
pub const Geometry = struct {
    chunk: usize = 9,
    right: usize = 4,
    fifo: usize = 264,
    cache: usize = 264,
    update: usize = 222,

    pub fn validate(g: Geometry) !void {
        if (g.chunk < 1 or g.update < 1) return error.InvalidGeometry;
        if (g.cache < (1 + SIL_PER_SPK) * N_SPK) return error.InvalidGeometry;
        if (g.chunk > 512 or g.right > 64 or g.fifo > 512 or g.cache > 512 or g.update > 512)
            return error.InvalidGeometry;
    }
    /// Longest sequence the encoder sees.
    pub fn maxFrames(g: Geometry) usize {
        return g.cache + g.fifo + g.chunk + g.right;
    }
};

// ── log-mel ──────────────────────────────────────────────────────────
/// NeMo log-mel, computed only for frames whose 512-sample window is fully
/// covered, so chunk boundaries never change a frame.
pub const Mel = struct {
    basis: []const f32, // [N_MELS][N_BINS]
    k_begin: [N_MELS]u16,
    k_end: [N_MELS]u16,
    window: [WIN]f32,
    tw_re: [N_FFT / 2]f32,
    tw_im: [N_FFT / 2]f32,
    /// Pre-emphasised signal; index 0 is sample `base` of the left-padded one.
    buf: std.ArrayList(f32) = .empty,
    last: f32 = 0,
    started: bool = false,

    pub fn init(a: std.mem.Allocator, basis: []const f32) !Mel {
        std.debug.assert(basis.len == N_MELS * N_BINS);
        var self = Mel{ .basis = basis, .k_begin = undefined, .k_end = undefined, .window = undefined, .tw_re = undefined, .tw_im = undefined };
        for (0..N_MELS) |m| {
            const row = basis[m * N_BINS ..][0..N_BINS];
            var b: usize = 0;
            while (b < N_BINS and row[b] == 0) b += 1;
            var e: usize = N_BINS;
            while (e > b and row[e - 1] == 0) e -= 1;
            self.k_begin[m] = @intCast(b);
            self.k_end[m] = @intCast(e);
        }
        for (&self.window, 0..) |*w, i| {
            const x = 2.0 * std.math.pi * @as(f64, @floatFromInt(i)) / (WIN - 1);
            w.* = @floatCast(0.5 * (1.0 - @cos(x)));
        }
        for (0..N_FFT / 2) |k| {
            const x = -2.0 * std.math.pi * @as(f64, @floatFromInt(k)) / N_FFT;
            self.tw_re[k] = @floatCast(@cos(x));
            self.tw_im[k] = @floatCast(@sin(x));
        }
        try self.buf.appendNTimes(a, 0, N_FFT / 2);
        return self;
    }

    pub fn deinit(self: *Mel, a: std.mem.Allocator) void {
        self.buf.deinit(a);
    }

    /// Appends the mel frames that `pcm` completes to `out`.
    pub fn push(self: *Mel, a: std.mem.Allocator, pcm: []const f32, out: *std.ArrayList(f32)) !void {
        try self.buf.ensureUnusedCapacity(a, pcm.len);
        for (pcm) |x| {
            self.buf.appendAssumeCapacity(if (self.started) x - PREEMPH * self.last else x);
            self.started = true;
            self.last = x;
        }
        try self.drain(a, out);
    }

    /// Zero-pads the right edge after pre-emphasis, as torch.stft(center=True) does.
    pub fn finish(self: *Mel, a: std.mem.Allocator, out: *std.ArrayList(f32)) !void {
        if (!self.started) return;
        try self.buf.appendNTimes(a, 0, N_FFT / 2);
        try self.drain(a, out);
    }

    fn drain(self: *Mel, a: std.mem.Allocator, out: *std.ArrayList(f32)) !void {
        var pos: usize = 0;
        while (pos + N_FFT <= self.buf.items.len) : (pos += HOP) {
            const dst = try out.addManyAsArray(a, N_MELS);
            self.frame(self.buf.items[pos..][0..N_FFT], dst);
        }
        const rest = self.buf.items.len - pos;
        std.mem.copyForwards(f32, self.buf.items[0..rest], self.buf.items[pos..]);
        self.buf.shrinkRetainingCapacity(rest);
    }

    fn frame(self: *const Mel, x: *const [N_FFT]f32, dst: *[N_MELS]f32) void {
        var re = @as([N_FFT]f32, @splat(0));
        var im = @as([N_FFT]f32, @splat(0));
        const bits = @ctz(@as(u32, N_FFT));
        for (0..WIN) |i| {
            const n: u32 = @intCast(WIN_OFF + i);
            re[@bitReverse(n) >> @intCast(32 - bits)] = x[n] * self.window[i];
        }
        var len: usize = 2;
        while (len <= N_FFT) : (len <<= 1) {
            const half = len / 2;
            const step = N_FFT / len;
            var i: usize = 0;
            while (i < N_FFT) : (i += len) {
                for (0..half) |k| {
                    const wr = self.tw_re[k * step];
                    const wi = self.tw_im[k * step];
                    const p = i + k;
                    const q = p + half;
                    const vr = re[q] * wr - im[q] * wi;
                    const vi = re[q] * wi + im[q] * wr;
                    re[q] = re[p] - vr;
                    im[q] = im[p] - vi;
                    re[p] += vr;
                    im[p] += vi;
                }
            }
        }
        var power: [N_BINS]f32 = undefined;
        for (&power, 0..) |*p, k| p.* = re[k] * re[k] + im[k] * im[k];
        for (dst, 0..) |*d, m| {
            const row = self.basis[m * N_BINS ..][0..N_BINS];
            var acc: f32 = 0;
            for (self.k_begin[m]..self.k_end[m]) |k| acc += row[k] * power[k];
            d.* = @log(acc + LOG_GUARD);
        }
    }
};

// ── speaker cache + FIFO ─────────────────────────────────────────────
const SIL_PER_SPK = 1;
const SCORE_FLOOR: f32 = 0.25;
const BOOST_LATEST: f32 = 0.05;
const STRONG_RATE = 0.75;
const WEAK_RATE = 1.5;
const MIN_POS_RATE = 0.5;
const NEG_INF = -std.math.inf(f32);

pub const State = struct {
    geo: Geometry,
    silence: [D]f32,
    /// Cache rows followed by FIFO rows: exactly the encoder's state prefix.
    embs: std.ArrayList(f32) = .empty,
    n_cache: usize = 0,
    n_fifo: usize = 0,
    /// Predictions of the cache rows; empty until the first compression.
    cache_preds: std.ArrayList([N_SPK]f32) = .empty,

    pub fn deinit(self: *State, a: std.mem.Allocator) void {
        self.embs.deinit(a);
        self.cache_preds.deinit(a);
    }

    pub fn frames(self: State) usize {
        return self.n_cache + self.n_fifo;
    }

    /// Whether `update` with this many new frames reads predictions of the
    /// state rows. Otherwise the head can skip them.
    pub fn needsStatePreds(self: State, chunk: usize) bool {
        return self.n_fifo + chunk > self.geo.fifo;
    }

    /// Adds the chunk (without its right context). `preds` has one row per
    /// state row and chunk row; state rows are read only if needsStatePreds.
    pub fn update(self: *State, a: std.mem.Allocator, chunk_embs: []const f32, preds: []const [N_SPK]f32) !void {
        const chunk = chunk_embs.len / D;
        const old_fifo = self.n_fifo;
        const pops = self.needsStatePreds(chunk);
        std.debug.assert(!pops or preds.len == self.frames() + chunk);
        try self.embs.appendSlice(a, chunk_embs);
        self.n_fifo += chunk;
        if (!pops) return;

        var pop = self.geo.update;
        if (old_fifo + chunk > self.geo.fifo) pop = @max(pop, old_fifo + chunk - self.geo.fifo);
        pop = @min(pop, self.n_fifo);
        const old_cache = self.n_cache;
        const popped = preds[old_cache..][0..pop];
        // The popped rows already follow the cache rows in `embs`.
        self.n_cache += pop;
        self.n_fifo -= pop;
        if (self.cache_preds.items.len > 0) {
            try self.cache_preds.appendSlice(a, popped);
        } else if (self.n_cache > self.geo.cache) {
            // First compression: seed with this step's predictions.
            try self.cache_preds.appendSlice(a, preds[0 .. old_cache + pop]);
        }
        if (self.n_cache > self.geo.cache) try self.compress(a);
    }

    /// NeMo `_compress_spkcache`: keep the best-scoring (speaker, frame) pairs
    /// in speaker-major order, with learned silence between speakers.
    fn compress(self: *State, a: std.mem.Allocator) !void {
        const n = self.n_cache;
        const cap = self.geo.cache;
        const preds = self.cache_preds.items;
        std.debug.assert(preds.len == n);
        const per_spk: f64 = @floatFromInt(cap / N_SPK - SIL_PER_SPK);
        const strong_k: usize = @intFromFloat(@floor(per_spk * STRONG_RATE));
        const weak_k: usize = @intFromFloat(@floor(per_spk * WEAK_RATE));
        const min_pos: usize = @intFromFloat(@floor(per_spk * MIN_POS_RATE));
        const log_half = @log(@as(f32, 0.5));

        const scores = try a.alloc([N_SPK]f32, n);
        defer a.free(scores);
        var positive = @as([N_SPK]usize, @splat(0));
        for (scores, preds) |*row, p| {
            var others: f32 = 0;
            for (p) |v| others += @log(@max(1 - v, SCORE_FLOOR));
            for (row, p, &positive) |*s, v, *count| {
                s.* = @log(@max(v, SCORE_FLOOR)) - @log(@max(1 - v, SCORE_FLOOR)) + others - log_half;
                if (!(v > 0.5)) s.* = NEG_INF;
                if (s.* > 0) count.* += 1;
            }
        }
        for (scores, 0..) |*row, f| for (row, positive) |*s, count| {
            if (count >= min_pos and !(s.* > 0)) s.* = NEG_INF; // overlapped speech
            if (f >= cap) s.* += BOOST_LATEST;
        };

        const order = try a.alloc(u32, n);
        defer a.free(order);
        for ([_]usize{ strong_k, weak_k }, [_]f32{ -2 * log_half, -log_half }) |k, boost| {
            for (0..N_SPK) |s| {
                for (order, 0..) |*o, i| o.* = @intCast(i);
                std.mem.sortUnstable(u32, order, ByScore{ .scores = scores, .n_pad = n, .spk = s }, ByScore.column);
                for (order[0..@min(k, n)]) |f| scores[f][s] += boost;
            }
        }

        // Flat index = speaker * n_pad + frame; frames past `n` are silence and
        // always survive.
        const n_pad = n + SIL_PER_SPK;
        const flat = try a.alloc(u32, N_SPK * n_pad);
        defer a.free(flat);
        for (flat, 0..) |*o, i| o.* = @intCast(i);
        const by = ByScore{ .scores = scores, .n_pad = n_pad, .spk = 0 };
        std.mem.sortUnstable(u32, flat, by, ByScore.global);
        const picked = flat[0..cap];
        for (picked) |*i| if (by.score(i.*) == NEG_INF) {
            i.* = std.math.maxInt(u32); // unused slot → silence at the end
        };
        std.mem.sortUnstable(u32, picked, {}, std.sort.asc(u32));

        const new_embs = try a.alloc(f32, cap * D);
        defer a.free(new_embs);
        const new_preds = try a.alloc([N_SPK]f32, cap);
        defer a.free(new_preds);
        for (picked, 0..) |i, j| {
            const f = i % n_pad;
            const silent = i == std.math.maxInt(u32) or f >= n;
            @memcpy(new_embs[j * D ..][0..D], if (silent) &self.silence else self.embs.items[f * D ..][0..D]);
            new_preds[j] = if (silent) @as([N_SPK]f32, @splat(0)) else preds[f];
        }
        try self.embs.replaceRange(a, 0, n * D, new_embs);
        self.cache_preds.clearRetainingCapacity();
        try self.cache_preds.appendSlice(a, new_preds);
        self.n_cache = cap;
    }
};

/// Descending score, ties toward the lower index: a total order.
const ByScore = struct {
    scores: []const [N_SPK]f32,
    n_pad: usize,
    spk: usize,

    fn score(c: ByScore, i: u32) f32 {
        const f = i % c.n_pad;
        return if (f >= c.scores.len) std.math.inf(f32) else c.scores[f][i / c.n_pad];
    }
    fn column(c: ByScore, x: u32, y: u32) bool {
        const sx = c.scores[x][c.spk];
        const sy = c.scores[y][c.spk];
        return if (sx != sy) sx > sy else x < y;
    }
    fn global(c: ByScore, x: u32, y: u32) bool {
        const sx = c.score(x);
        const sy = c.score(y);
        return if (sx != sy) sx > sy else x < y;
    }
};

// ── segments ─────────────────────────────────────────────────────────
pub const Segmentation = struct {
    onset: f32 = 0.641,
    offset: f32 = 0.561,
    pad_onset: f64 = 0.229,
    pad_offset: f64 = 0.079,
    min_on: f64 = 0.511,
    min_off: f64 = 0.296,
};

pub const Segment = struct { t0: f64, t1: f64, spk: u8 };

/// Speech segments of every speaker in `probs`, ordered by start time.
pub fn segments(a: std.mem.Allocator, probs: []const [N_SPK]f32, cfg: Segmentation, out: *std.ArrayList(Segment)) !void {
    const total = @as(f64, @floatFromInt(probs.len)) * SEC_PER_FRAME;
    const first = out.items.len;
    for (0..N_SPK) |s| {
        var open: ?Segment = null; // merged but not yet emitted
        var start: ?usize = null;
        for (0..probs.len + 1) |f| {
            const end = f == probs.len;
            if (start == null) {
                if (!end and probs[f][s] > cfg.onset) start = f;
                continue;
            }
            if (!end and !(probs[f][s] < cfg.offset)) continue;
            const t0 = @max(0.0, @as(f64, @floatFromInt(start.?)) * SEC_PER_FRAME - cfg.pad_onset);
            const t1 = if (end) total else @min(total, @as(f64, @floatFromInt(f)) * SEC_PER_FRAME + cfg.pad_offset);
            start = null;
            if (open) |*o| {
                if (t0 - o.t1 < cfg.min_off) {
                    o.t1 = @max(o.t1, t1);
                    continue;
                }
                if (o.t1 - o.t0 >= cfg.min_on) try out.append(a, o.*);
            }
            open = .{ .t0 = t0, .t1 = t1, .spk = @intCast(s) };
        }
        if (open) |o| if (o.t1 - o.t0 >= cfg.min_on) try out.append(a, o);
    }
    std.mem.sort(Segment, out.items[first..], {}, struct {
        fn less(_: void, x: Segment, y: Segment) bool {
            return x.t0 < y.t0;
        }
    }.less);
}

// ── tests ────────────────────────────────────────────────────────────
test "mel frames do not depend on how the audio is split" {
    const a = std.testing.allocator;
    const basis = try a.alloc(f32, N_MELS * N_BINS);
    defer a.free(basis);
    @memset(basis, 0);
    for (0..N_MELS) |m| {
        basis[m * N_BINS + 2 * m] = 0.5;
        basis[m * N_BINS + 2 * m + 1] = 1;
    }
    var pcm: [4321]f32 = undefined;
    var rng = std.Random.DefaultPrng.init(1);
    for (&pcm) |*x| x.* = rng.random().float(f32) - 0.5;

    var whole = std.ArrayList(f32).empty;
    defer whole.deinit(a);
    var m1 = try Mel.init(a, basis);
    defer m1.deinit(a);
    try m1.push(a, &pcm, &whole);
    try m1.finish(a, &whole);

    var parts = std.ArrayList(f32).empty;
    defer parts.deinit(a);
    var m2 = try Mel.init(a, basis);
    defer m2.deinit(a);
    var i: usize = 0;
    while (i < pcm.len) : (i += 97) try m2.push(a, pcm[i..@min(pcm.len, i + 97)], &parts);
    try m2.finish(a, &parts);

    try std.testing.expectEqual(@as(usize, (4321 / HOP + 1) * N_MELS), whole.items.len);
    try std.testing.expectEqualSlices(f32, whole.items, parts.items);
}

test "a tone lands in its own FFT bin" {
    const a = std.testing.allocator;
    const basis = try a.alloc(f32, N_MELS * N_BINS);
    defer a.free(basis);
    @memset(basis, 0);
    for (0..N_MELS) |m| basis[m * N_BINS + m] = 1; // mel m = FFT bin m
    var pcm: [1600]f32 = undefined;
    for (&pcm, 0..) |*x, n| x.* = @sin(2.0 * std.math.pi * 40.0 / 512.0 * @as(f32, @floatFromInt(n)));
    var out = std.ArrayList(f32).empty;
    defer out.deinit(a);
    var mel = try Mel.init(a, basis);
    defer mel.deinit(a);
    try mel.push(a, &pcm, &out);
    const mid = out.items[4 * N_MELS ..][0..N_MELS];
    try std.testing.expectEqual(@as(usize, 40), std.mem.indexOfMax(f32, mid));
}

/// Speaker-coded frames: speaker `s` alone, embedding value s * 1000 + frame.
fn testChunk(embs: []f32, preds: [][N_SPK]f32, first_frame: usize, spk: usize) void {
    for (preds, 0..) |*p, i| {
        p.* = @as([N_SPK]f32, @splat(0.01));
        p[spk] = 0.95;
        @memset(embs[i * D ..][0..D], @floatFromInt(spk * 1000 + first_frame + i));
    }
}

test "the cache fills, then compresses into speaker order with silence between" {
    const a = std.testing.allocator;
    const geo = Geometry{ .chunk = 4, .right = 0, .fifo = 8, .cache = 32, .update = 8 };
    try geo.validate();
    var st = State{ .geo = geo, .silence = @as([D]f32, @splat(-1)) };
    defer st.deinit(a);
    var embs: [4 * D]f32 = undefined;
    var all = std.ArrayList([N_SPK]f32).empty;
    defer all.deinit(a);
    for (0..40) |step| {
        const spk = (step / 3) % 2;
        var chunk: [4][N_SPK]f32 = undefined;
        testChunk(&embs, &chunk, step * 4, spk);
        // The encoder re-predicts every state row; rebuild that from the codes.
        all.clearRetainingCapacity();
        for (0..st.frames()) |r| {
            const code = st.embs.items[r * D];
            var p = @as([N_SPK]f32, @splat(0.01));
            if (code >= 0) p[if (code >= 1000) 1 else 0] = 0.95;
            try all.append(a, p);
        }
        try all.appendSlice(a, &chunk);
        try st.update(a, &embs, all.items);
        try std.testing.expect(st.n_cache <= geo.cache and st.n_fifo <= geo.fifo);
        try std.testing.expectEqual(st.frames() * D, st.embs.items.len);
    }
    try std.testing.expectEqual(geo.cache, st.n_cache);
    try std.testing.expectEqual(geo.cache, st.cache_preds.items.len);
    // Block order: speaker 0 frames ascending, silence, speaker 1, silence.
    var last: f32 = -1;
    var block: usize = 0;
    var seen = [_]usize{ 0, 0 };
    for (0..st.n_cache) |r| {
        const code = st.embs.items[r * D];
        if (code < 0) {
            block += 1;
            last = -1;
            continue;
        }
        const spk: usize = if (code >= 1000) 1 else 0;
        try std.testing.expectEqual(block, spk);
        try std.testing.expect(code > last);
        last = code;
        seen[spk] += 1;
    }
    // All clean frames tie here, so only the weak boost (1.5 * per-speaker share
    // of 3, floored) guarantees a speaker's place.
    try std.testing.expect(seen[0] >= 4 and seen[1] >= 4);
}

test "segments apply hysteresis, padding, gap filling and the minimum length" {
    const a = std.testing.allocator;
    const probs = try a.alloc([N_SPK]f32, 1000);
    defer a.free(probs);
    @memset(probs, @as([N_SPK]f32, @splat(0)));
    for (probs[100..200]) |*p| p[0] = 0.9;
    for (probs[200..210]) |*p| p[0] = 0.6; // between offset and onset: stays open
    for (probs[260..300]) |*p| p[0] = 0.9; // 0.5 s raw gap, 0.19 s after padding
    for (probs[500..510]) |*p| p[1] = 0.9; // 0.1 s + padding < 0.511 s
    for (probs[900..]) |*p| p[2] = 0.9; // still open at the end
    var out = std.ArrayList(Segment).empty;
    defer out.deinit(a);
    try segments(a, probs, .{}, &out);
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
    try std.testing.expectApproxEqAbs(@as(f64, 0.771), out.items[0].t0, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 3.079), out.items[0].t1, 1e-9);
    try std.testing.expectEqual(@as(u8, 2), out.items[1].spk);
    try std.testing.expectApproxEqAbs(@as(f64, 10.0), out.items[1].t1, 1e-9);
}
