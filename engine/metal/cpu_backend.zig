// cpu_backend.zig — the engine's kernels on CPU cores, for machines without
// Metal (Windows). `metal_backend.zig` forwards every call here when `cpu_build`
// is set, so transcribe/encoder/decoder/diarization run unchanged: a kernel is
// still found by name and still takes its arguments in the .metal order.
//
// Dispatches run at once on a thread pool; command buffers and `sync` have
// nothing left to do. Vectors are 16 floats wide: two AVX2 registers, four NEON.
const std = @import("std");
const host = @import("host.zig");

const Allocator = std.mem.Allocator;
const V = @Vector(16, f32);
const VH = @Vector(16, f16);
const W = 16; // lanes of V; also the packed panel width
const MR = 6; // rows of the micro-kernel: 12 accumulators, 2 for B, 1 broadcast
const KC = 384;
const pages = std.heap.page_allocator;

pub const Error = error{ FunctionNotFound, AllocFailed };

// ── thread pool ──────────────────────────────────────────────────────────────
// `ticket` holds the task count (high half) and the next task (low half), so a
// late worker can never pair an old index with a new job.
const Job = struct { run: *const fn (*const anyopaque, usize) void, ctx: *const anyopaque };
var job: Job = undefined;
var ticket: std.atomic.Value(u64) = .init(0);
var finished: std.atomic.Value(u32) = .init(0);
var wakeups: std.atomic.Value(u32) = .init(0);
var sleepers: std.atomic.Value(u32) = .init(0);
var owner: std.Io.Mutex = .init;
var n_threads: usize = 1;
threadlocal var serial = false; // set on workers, and wherever nesting is not wanted

pub fn init() void {
    detectDot();
    const wanted = if (host.getenv("MADI_CPU_THREADS")) |s| std.fmt.parseInt(usize, s, 10) catch 0 else 0;
    const total = std.math.clamp(if (wanted > 0) wanted else physicalCores(), 1, 32);
    for (1..total) |_| {
        const t = std.Thread.spawn(.{}, worker, .{}) catch break;
        t.detach();
        n_threads += 1;
    }
}

pub fn threadCount() usize {
    return n_threads;
}

/// Two hardware threads of one core share its multipliers, so count cores.
fn physicalCores() usize {
    const logical = std.Thread.getCpuCount() catch 4;
    if (@import("builtin").os.tag != .windows) return logical;
    const Info = extern struct { mask: usize, relationship: u32, detail: [2]u64 align(8) };
    const k32 = struct {
        extern "kernel32" fn GetLogicalProcessorInformation(buffer: ?[*]Info, length: *u32) callconv(.winapi) c_int;
    };
    var buffer: [512]Info = undefined;
    var length: u32 = @sizeOf(@TypeOf(buffer));
    if (k32.GetLogicalProcessorInformation(&buffer, &length) == 0) return logical;
    var cores: usize = 0;
    for (buffer[0 .. length / @sizeOf(Info)]) |entry| cores += @intFromBool(entry.relationship == 0);
    return if (cores == 0) logical else cores;
}

fn worker() void {
    serial = true;
    const io = host.process.io;
    while (true) {
        if (takeTasks()) continue;
        var spins: u32 = 0;
        while (spins < 4000 and !pending()) : (spins += 1) std.atomic.spinLoopHint();
        if (spins < 4000) continue;
        _ = sleepers.fetchAdd(1, .seq_cst);
        const seen = wakeups.load(.seq_cst);
        if (!pending()) io.futexWaitUncancelable(u32, &wakeups.raw, seen);
        _ = sleepers.fetchSub(1, .seq_cst);
    }
}

fn pending() bool {
    const t = ticket.load(.seq_cst);
    return @as(u32, @truncate(t)) < t >> 32;
}

fn takeTasks() bool {
    var any = false;
    while (pending()) {
        const t = ticket.fetchAdd(1, .acq_rel);
        const index: u32 = @truncate(t);
        if (index >= t >> 32) break;
        job.run(job.ctx, index);
        _ = finished.fetchAdd(1, .release);
        any = true;
    }
    return any;
}

/// Calls `ctx.run(i)` for every i < n, on all threads; returns when all are done.
fn parallel(n: usize, ctx: anytype) void {
    const Ctx = @TypeOf(ctx);
    if (n <= 1 or serial or n_threads == 1) {
        for (0..n) |i| ctx.run(i);
        return;
    }
    const thunk = struct {
        fn run(p: *const anyopaque, i: usize) void {
            @as(*const Ctx, @ptrCast(@alignCast(p))).run(i);
        }
    };
    const io = host.process.io;
    owner.lockUncancelable(io);
    defer owner.unlock(io);
    job = .{ .run = thunk.run, .ctx = @ptrCast(&ctx) };
    finished.store(0, .monotonic);
    ticket.store(@as(u64, n) << 32, .seq_cst);
    _ = wakeups.fetchAdd(1, .seq_cst);
    if (sleepers.load(.seq_cst) > 0) io.futexWake(u32, &wakeups.raw, std.math.maxInt(u32));
    // Tasks never start another job, so the caller works like any other thread.
    serial = true;
    _ = takeTasks();
    serial = false;
    var spins: u32 = 0;
    while (finished.load(.acquire) < n) : (spins +|= 1) {
        if (spins < 4000) std.atomic.spinLoopHint() else std.Thread.yield() catch {};
    }
}

/// Splits `n` items into chunks of at least `grain` and runs `ctx.range(lo, hi)`.
fn ranges(n: usize, grain: usize, ctx: anytype) void {
    const chunks = std.math.clamp(n / @max(1, grain), 1, n_threads * 4);
    const Split = struct {
        n: usize,
        chunks: usize,
        ctx: @TypeOf(ctx),
        fn run(self: @This(), i: usize) void {
            self.ctx.range(self.n * i / self.chunks, self.n * (i + 1) / self.chunks);
        }
    };
    parallel(chunks, Split{ .n = n, .chunks = chunks, .ctx = ctx });
}

// ── memory ───────────────────────────────────────────────────────────────────
const HEADER = 64;

/// Zeroed, like a fresh Metal buffer.
pub fn alloc(size: usize) Error![*]u8 {
    const raw = pages.alignedAlloc(u8, .fromByteUnits(HEADER), size + HEADER) catch return error.AllocFailed;
    @as(*usize, @ptrCast(raw.ptr)).* = raw.len;
    return raw.ptr + HEADER;
}

pub fn free(ptr: *anyopaque) void {
    const raw: [*]align(HEADER) u8 = @alignCast(@as([*]u8, @ptrCast(ptr)) - HEADER);
    pages.free(raw[0..@as(*usize, @ptrCast(raw)).*]);
}

/// A buffer that only grows.
const Pool = struct {
    data: []align(64) f32 = &.{},

    fn get(self: *Pool, n: usize) []align(64) f32 {
        if (self.data.len < n) {
            if (self.data.len > 0) pages.free(self.data);
            self.data = pages.alignedAlloc(f32, .@"64", n) catch @panic("out of memory");
        }
        return self.data[0..n];
    }
};
threadlocal var scratch: [4]Pool = @splat(.{});

// ── vector helpers ───────────────────────────────────────────────────────────
inline fn vec(x: f32) V {
    return @splat(x);
}
inline fn load(comptime T: type, p: [*]const T) V {
    const x: @Vector(W, T) = p[0..W].*;
    return if (T == f32) x else @floatCast(x);
}
inline fn store(comptime T: type, p: [*]T, x: V) void {
    p[0..W].* = if (T == f32) x else @as(VH, @floatCast(x));
}

fn convert(comptime To: type, comptime From: type, dst: [*]To, src: [*]const From, n: usize) void {
    var i: usize = 0;
    while (i + W <= n) : (i += W) store(To, dst + i, load(From, src + i));
    while (i < n) : (i += 1) dst[i] = @floatCast(src[i]);
}

inline fn exp(x: V) V {
    const y = @min(@max(x, vec(-87)), vec(88));
    const n = @round(y * vec(1.44269504088896341));
    var r = @mulAdd(V, n, vec(-0.693359375), y);
    r = @mulAdd(V, n, vec(2.12194440e-4), r);
    var p = vec(1.9875691500e-4);
    inline for (.{ 1.3981999507e-3, 8.3334519073e-3, 4.1665795894e-2, 1.6666665459e-1, 5.0000001201e-1, 1, 1 }) |c| p = @mulAdd(V, p, r, vec(c));
    const e: @Vector(W, i32) = @intFromFloat(n);
    return p * @as(V, @bitCast((e + @as(@Vector(W, i32), @splat(127))) << @splat(23)));
}

/// The error-function GELU of the .metal kernels (same polynomial).
inline fn gelu(x: V) V {
    const z = x * vec(0.7071067811865476);
    const a = @abs(z);
    const t = vec(1) / @mulAdd(V, a, vec(0.3275911), vec(1));
    var p = @mulAdd(V, vec(1.061405429), t, vec(-1.453152027));
    p = @mulAdd(V, p, t, vec(1.421413741));
    p = @mulAdd(V, p, t, vec(-0.284496736));
    p = @mulAdd(V, p, t, vec(0.254829592));
    const e = vec(1) - p * t * exp(-a * a);
    const erf = @select(f32, z < vec(0), -e, e);
    return vec(0.5) * x * (vec(1) + erf);
}

inline fn geluTanh(x: f32) f32 {
    return 0.5 * x * (1 + std.math.tanh(0.7978845608 * (x + 0.044715 * x * x * x)));
}

fn interleave(first: i32) @Vector(16, i32) {
    var m: @Vector(16, i32) = undefined;
    for (0..8) |j| {
        m[2 * j] = first + j;
        m[2 * j + 1] = ~(first + @as(i32, j));
    }
    return m;
}
const LOW = interleave(0);
const HIGH = interleave(8);

/// 16 rows of 16 → 16 columns of 16.
inline fn transpose(comptime T: type, rows: [16]@Vector(16, T)) [16]@Vector(16, T) {
    var r = rows;
    inline for (0..4) |_| {
        var s: [16]@Vector(16, T) = undefined;
        inline for (0..8) |i| {
            s[2 * i] = @shuffle(T, r[i], r[i + 8], LOW);
            s[2 * i + 1] = @shuffle(T, r[i], r[i + 8], HIGH);
        }
        r = s;
    }
    return r;
}

// ── matrix product ───────────────────────────────────────────────────────────
const Q8 = struct { qs: [*]const i8, scales: [*]const f16 };

/// The right-hand matrix, K rows by N columns however it is stored.
const Right = union(enum) {
    f16: [*]const f16, // [K][N]
    f32: struct { p: [*]const f32, ld: usize }, // [K][ld]
    f32t: struct { p: [*]const f32, ld: usize }, // [N][ld ≥ K]
    q8: Q8, // [N][K], one scale per 32 values

    /// Columns n0..n0+16 as [K][16]; columns past N are zero.
    fn pack(self: Right, out: [*]f32, n0: usize, N: usize, K: usize) void {
        const width = @min(W, N - n0);
        switch (self) {
            inline .f16, .f32 => |m, tag| {
                const T = if (tag == .f16) f16 else f32;
                const base = if (tag == .f16) m else m.p;
                const ld = if (tag == .f16) N else m.ld;
                for (0..K) |k| {
                    const row = base + k * ld + n0;
                    if (width == W) {
                        store(f32, out + k * W, load(T, row));
                    } else for (0..W) |i| out[k * W + i] = if (i < width) row[i] else 0;
                }
            },
            .f32t => |m| {
                var k: usize = 0;
                if (width == W) while (k + W <= K) : (k += W) {
                    var r: [W]V = undefined;
                    for (&r, 0..) |*v, i| v.* = m.p[(n0 + i) * m.ld + k ..][0..W].*;
                    for (transpose(f32, r), 0..) |v, i| store(f32, out + (k + i) * W, v);
                };
                while (k < K) : (k += 1) for (0..W) |i| {
                    out[k * W + i] = if (i < width) m.p[(n0 + i) * m.ld + k] else 0;
                };
            },
            .q8 => |m| {
                std.debug.assert(K % 32 == 0);
                for (0..K / 32) |b| {
                    var s: [W]f32 = @splat(0);
                    for (0..width) |i| s[i] = m.scales[(n0 + i) * (K / 32) + b];
                    for (0..2) |half| {
                        const k = b * 32 + half * W;
                        var r: [W]@Vector(W, i8) = @splat(@splat(0));
                        for (0..width) |i| r[i] = m.qs[(n0 + i) * K + k ..][0..W].*;
                        for (transpose(i8, r), 0..) |v, i| {
                            const wide: V = @floatFromInt(@as(@Vector(W, i32), v));
                            store(f32, out + (k + i) * W, wide * @as(V, s));
                        }
                    }
                }
            },
        }
    }
};

/// c[rows][16] (+)= a[rows][k] · b[k][16], b being one packed panel.
fn micro(comptime rows: usize, k: usize, a: [*]const f32, lda: usize, b: [*]const f32, c: [*]f32, ldc: usize, add: bool) void {
    var acc: [rows]V = @splat(@splat(0));
    if (add) {
        inline for (0..rows) |r| acc[r] = load(f32, c + r * ldc);
    }
    for (0..k) |p| {
        const col = load(f32, b + p * W);
        inline for (0..rows) |r| acc[r] = @mulAdd(V, vec(a[r * lda + p]), col, acc[r]);
    }
    inline for (0..rows) |r| store(f32, c + r * ldc, acc[r]);
}

fn microRows(rows: usize, k: usize, a: [*]const f32, lda: usize, b: [*]const f32, c: [*]f32, ldc: usize, add: bool) void {
    switch (rows) {
        inline 1...MR => |r| micro(r, k, a, lda, b, c, ldc, add),
        else => unreachable,
    }
}

const After = struct { bias: ?[*]const f32 = null, gelu: bool = false };

fn Gemm(comptime A: type, comptime C: type) type {
    return struct {
        a: [*]const A,
        lda: usize,
        panels: [*]const f32,
        c: [*]C,
        ldc: usize,
        M: usize,
        N: usize,
        K: usize,
        mc: usize,
        nc: usize,
        after: After,

        fn run(self: @This(), task: usize) void {
            const cols = std.math.divCeil(usize, self.N, self.nc) catch unreachable;
            const m0 = task / cols * self.mc;
            const n0 = task % cols * self.nc;
            const m = @min(self.mc, self.M - m0);
            const n = @min(self.nc, self.N - n0);
            const wide = std.mem.alignForward(usize, n, W);
            const acc = scratch[0].get(m * wide);
            const rows = scratch[1].get(m * KC);
            var k0: usize = 0;
            while (k0 < self.K) : (k0 += KC) {
                const k = @min(KC, self.K - k0);
                for (0..m) |r| convert(f32, A, rows.ptr + r * KC, self.a + (m0 + r) * self.lda + k0, k);
                var j: usize = 0;
                while (j < n) : (j += W) {
                    const panel = self.panels + (n0 + j) * self.K + k0 * W;
                    var r: usize = 0;
                    while (r < m) : (r += MR)
                        microRows(@min(MR, m - r), k, rows.ptr + r * KC, KC, panel, acc.ptr + r * wide + j, wide, k0 > 0);
                }
            }
            for (0..m) |r| {
                const row = acc.ptr + r * wide;
                finish(self.after, row, n0, n, wide);
                convert(C, f32, self.c + (m0 + r) * self.ldc + n0, row, n);
            }
        }
    };
}

const Pack = struct {
    right: Right,
    out: [*]f32,
    N: usize,
    K: usize,
    fn range(self: Pack, lo: usize, hi: usize) void {
        for (lo..hi) |j| self.right.pack(self.out + j * W * self.K, j * W, self.N, self.K);
    }
};

/// Packed right-hand sides of pooled products; `owner_thread` jobs only overlap
/// between lanes, which take turns through this lock.
var packed_right: Pool = .{};
var gemm_lock: std.Io.Mutex = .init;

/// C[M][N] = A[M][K] · B[K][N], then the optional bias and GELU.
fn gemm(comptime A: type, comptime C: type, a: [*]const A, right: Right, c: [*]C, M: usize, N: usize, K: usize, after: After) void {
    if (M == 0 or N == 0) return;
    if (serial) return gemmStrided(A, C, a, K, right, c, N, M, N, K, after, scratch[2].get(packedLen(N, K)));
    const io = host.process.io;
    gemm_lock.lockUncancelable(io);
    defer gemm_lock.unlock(io);
    gemmStrided(A, C, a, K, right, c, N, M, N, K, after, packed_right.get(packedLen(N, K)));
}

fn packedLen(N: usize, K: usize) usize {
    return std.mem.alignForward(usize, N, W) * K;
}

fn gemmStrided(comptime A: type, comptime C: type, a: [*]const A, lda: usize, right: Right, c: [*]C, ldc: usize, M: usize, N: usize, K: usize, after: After, panels: []f32) void {
    ranges((N + W - 1) / W, 4, Pack{ .right = right, .out = panels.ptr, .N = N, .K = K });
    var mc: usize = 72;
    var nc: usize = 384;
    tiles(M, N, &mc, &nc);
    const tasks = ((M + mc - 1) / mc) * ((N + nc - 1) / nc);
    parallel(tasks, Gemm(A, C){ .a = a, .lda = lda, .panels = panels.ptr, .c = c, .ldc = ldc, .M = M, .N = N, .K = K, .mc = mc, .nc = nc, .after = after });
}

pub fn matmulF16(a: [*]const f16, b: [*]const f16, c: [*]f16, m: u32, n: u32, k: u32) void {
    gemm(f16, f16, a, .{ .f16 = b }, c, m, n, k, .{});
}
pub fn matmulF32(a: [*]const f32, b: [*]const f32, c: [*]f32, m: u32, n: u32, k: u32) void {
    gemm(f32, f32, a, .{ .f32 = .{ .p = b, .ld = n } }, c, m, n, k, .{});
}

// The speaker and voice models call BLAS directly, from their own threads.
fn sgemm(order: c_int, ta: c_int, tb: c_int, m: c_int, n: c_int, k: c_int, alpha: f32, a: [*]const f32, lda: c_int, b: [*]const f32, ldb: c_int, beta: f32, c: [*]f32, ldc: c_int) callconv(.c) void {
    std.debug.assert(order == 101 and ta == 111 and alpha == 1 and beta == 0);
    const N: usize = @intCast(n);
    const K: usize = @intCast(k);
    if (m == 0 or n == 0) return;
    const right: Right = if (tb == 111) .{ .f32 = .{ .p = b, .ld = @intCast(ldb) } } else .{ .f32t = .{ .p = b, .ld = @intCast(ldb) } };
    const was = serial;
    serial = true;
    defer serial = was;
    gemmStrided(f32, f32, a, @intCast(lda), right, c, @intCast(ldc), @intCast(m), N, K, .{}, scratch[2].get(packedLen(N, K)));
}
fn sgemv(order: c_int, trans: c_int, m: c_int, n: c_int, alpha: f32, a: [*]const f32, lda: c_int, x: [*]const f32, incx: c_int, beta: f32, y: [*]f32, incy: c_int) callconv(.c) void {
    std.debug.assert(order == 101 and trans == 111 and alpha == 1 and beta == 1 and incx == 1 and incy == 1);
    const N: usize = @intCast(n);
    for (y[0..@intCast(m)], 0..) |*o, r| o.* += dot(f32, a + r * @as(usize, @intCast(lda)), x, N);
}
pub fn exportBlas() void { // comptime
    @export(&sgemm, .{ .name = "cblas_sgemm" });
    @export(&sgemv, .{ .name = "cblas_sgemv" });
}

fn dot(comptime T: type, a: [*]const T, x: [*]const f32, n: usize) f32 {
    var s: [2]V = @splat(@splat(0));
    var i: usize = 0;
    while (i + 2 * W <= n) : (i += 2 * W) inline for (0..2) |j| {
        s[j] = @mulAdd(V, load(T, a + i + j * W), load(f32, x + i + j * W), s[j]);
    };
    while (i + W <= n) : (i += W) s[0] = @mulAdd(V, load(T, a + i), load(f32, x + i), s[0]);
    var total = @reduce(.Add, s[0] + s[1]);
    while (i < n) : (i += 1) total += @as(f32, a[i]) * x[i];
    return total;
}

// ── kernels ──────────────────────────────────────────────────────────────────
const Args = []const ?*const anyopaque;
const Kernel = *const fn ([3]u32, Args) void;

inline fn buf(comptime T: type, args: Args, i: usize) [*]T {
    return @as(*const [*]T, @ptrCast(@alignCast(args[i].?))).*;
}
inline fn maybe(comptime T: type, args: Args, i: usize) ?[*]T {
    return @as(*const ?[*]T, @ptrCast(@alignCast(args[i].?))).*;
}
inline fn num(args: Args, i: usize) usize {
    return @as(*const u32, @ptrCast(@alignCast(args[i].?))).*;
}
inline fn real(args: Args, i: usize) f32 {
    return @as(*const f32, @ptrCast(@alignCast(args[i].?))).*;
}

/// y = norm(x += mo + bias) per row; without `mo`, x is only read.
fn Norm(comptime T: type) type {
    return struct {
        x: [*]f32,
        mo: ?[*]const T,
        bias: ?[*]const f32,
        y: [*]T,
        gamma: [*]const f32,
        beta: [*]const f32,
        d: usize,
        eps: f32,

        fn range(s: @This(), lo: usize, hi: usize) void {
            for (lo..hi) |r| s.row(r);
        }
        fn row(s: @This(), r: usize) void {
            const x = s.x + r * s.d;
            const n = s.d;
            std.debug.assert(n % W == 0);
            var sum: V = @splat(0);
            var i: usize = 0;
            while (i < n) : (i += W) {
                var v = load(f32, x + i);
                if (s.mo) |mo| {
                    v += load(T, mo + r * n + i) + load(f32, s.bias.? + i);
                    store(f32, x + i, v);
                }
                sum += v;
            }
            const mean = vec(@reduce(.Add, sum) / @as(f32, @floatFromInt(n)));
            sum = @splat(0);
            i = 0;
            while (i < n) : (i += W) {
                const v = load(f32, x + i) - mean;
                sum = @mulAdd(V, v, v, sum);
            }
            const inv = vec(1 / @sqrt(@reduce(.Add, sum) / @as(f32, @floatFromInt(n)) + s.eps));
            i = 0;
            while (i < n) : (i += W)
                store(T, s.y + r * n + i, @mulAdd(V, (load(f32, x + i) - mean) * inv, load(f32, s.gamma + i), load(f32, s.beta + i)));
        }
    };
}
fn layerNorm(comptime T: type) Kernel {
    return struct {
        fn run(grid: [3]u32, a: Args) void {
            ranges(grid[0], 8, Norm(T){ .x = buf(f32, a, 0), .mo = null, .bias = null, .y = buf(T, a, 1), .gamma = buf(f32, a, 2), .beta = buf(f32, a, 3), .d = num(a, 4), .eps = real(a, 5) });
        }
    }.run;
}
fn residualNorm(comptime T: type) Kernel {
    return struct {
        fn run(grid: [3]u32, a: Args) void {
            ranges(grid[0], 8, Norm(T){ .x = buf(f32, a, 0), .mo = buf(T, a, 1), .bias = buf(f32, a, 2), .y = buf(T, a, 3), .gamma = buf(f32, a, 4), .beta = buf(f32, a, 5), .d = num(a, 6), .eps = real(a, 7) });
        }
    }.run;
}

fn biasAdd(comptime T: type) Kernel {
    return struct {
        x: [*]T,
        b: [*]const f32,
        d: usize,
        fn range(s: @This(), lo: usize, hi: usize) void {
            for (lo..hi) |r| for (s.x[r * s.d ..][0..s.d], s.b[0..s.d]) |*v, b| {
                v.* = @floatCast(@as(f32, v.*) + b);
            };
        }
        fn run(_: [3]u32, a: Args) void {
            const d = num(a, 3);
            ranges(num(a, 2) / d, 1 + 16384 / d, @This(){ .x = buf(T, a, 0), .b = buf(f32, a, 1), .d = d });
        }
    }.run;
}

fn geluInPlace(comptime T: type) Kernel {
    return struct {
        x: [*]T,
        fn range(s: @This(), lo: usize, hi: usize) void {
            for (lo..hi) |i| store(T, s.x + i * W, gelu(load(T, s.x + i * W)));
        }
        fn run(_: [3]u32, a: Args) void {
            std.debug.assert(num(a, 1) % W == 0);
            ranges(num(a, 1) / W, 512, @This(){ .x = buf(T, a, 0) });
        }
    }.run;
}

fn cast(comptime To: type, comptime From: type) Kernel {
    return struct {
        dst: [*]To,
        src: [*]const From,
        n: usize,
        fn range(s: @This(), lo: usize, hi: usize) void {
            const from = lo * 4096;
            convert(To, From, s.dst + from, s.src + from, @min(hi * 4096, s.n) - from);
        }
        fn run(_: [3]u32, a: Args) void {
            const n = num(a, 2);
            ranges((n + 4095) / 4096, 4, @This(){ .dst = buf(To, a, 0), .src = buf(From, a, 1), .n = n });
        }
    }.run;
}

// Convolution front end.
const Im2col = struct {
    col: [*]f16,
    in: [*]const f32,
    c_in: usize,
    l_in: usize,
    k: usize,
    stride: usize,
    pad: usize,
    fn range(s: Im2col, lo: usize, hi: usize) void {
        for (lo..hi) |t| for (0..s.k) |k| {
            const at = t * s.stride + k;
            const row = s.col + (t * s.k + k) * s.c_in;
            if (at < s.pad or at - s.pad >= s.l_in) {
                @memset(row[0..s.c_in], 0);
            } else for (0..s.c_in) |c| row[c] = @floatCast(s.in[c * s.l_in + at - s.pad]);
        };
    }
    fn run(_: [3]u32, a: Args) void {
        ranges(num(a, 7), 16, Im2col{ .col = buf(f16, a, 0), .in = buf(f32, a, 1), .c_in = num(a, 2), .l_in = num(a, 3), .k = num(a, 4), .stride = num(a, 5), .pad = num(a, 6) });
    }
};
const GeluTranspose = struct {
    out: [*]f32,
    in: [*]const f16,
    bias: [*]const f32,
    l: usize,
    c: usize,
    fn range(s: GeluTranspose, lo: usize, hi: usize) void {
        for (lo..hi) |c| for (0..s.l) |t| {
            s.out[c * s.l + t] = geluTanh(@as(f32, s.in[t * s.c + c]) + s.bias[c]);
        };
    }
    fn run(_: [3]u32, a: Args) void {
        ranges(num(a, 4), 8, GeluTranspose{ .out = buf(f32, a, 0), .in = buf(f16, a, 1), .bias = buf(f32, a, 2), .l = num(a, 3), .c = num(a, 4) });
    }
};
const GeluPos = struct {
    out: [*]f32,
    in: [*]const f16,
    bias: [*]const f32,
    pos: [*]const f32,
    c: usize,
    fn range(s: GeluPos, lo: usize, hi: usize) void {
        for (lo * s.c..hi * s.c) |i| s.out[i] = geluTanh(@as(f32, s.in[i]) + s.bias[i % s.c]) + s.pos[i];
    }
    fn run(_: [3]u32, a: Args) void {
        ranges(num(a, 4) / num(a, 5), 8, GeluPos{ .out = buf(f32, a, 0), .in = buf(f16, a, 1), .bias = buf(f32, a, 2), .pos = buf(f32, a, 3), .c = num(a, 5) });
    }
};

/// Q8 [N][K] → F16 [K][N].
const Dequantize = struct {
    out: [*]f16,
    w: Q8,
    n: usize,
    k: usize,
    fn range(s: Dequantize, lo: usize, hi: usize) void {
        const panel = scratch[3].get(W * s.k);
        for (lo..hi) |j| {
            (Right{ .q8 = s.w }).pack(panel.ptr, j * W, s.n, s.k);
            const width = @min(W, s.n - j * W);
            for (0..s.k) |k| convert(f16, f32, s.out + k * s.n + j * W, panel.ptr + k * W, width);
        }
    }
    fn run(_: [3]u32, a: Args) void {
        const n = num(a, 3);
        ranges((n + W - 1) / W, 4, Dequantize{ .out = buf(f16, a, 0), .w = .{ .qs = buf(i8, a, 1), .scales = buf(f16, a, 2) }, .n = n, .k = num(a, 4) });
    }
};

// ── 8-bit matrix product ─────────────────────────────────────────────────────
// Processors with a four-way 8-bit dot product (AVX-VNNI, AVX-512 VNNI, NEON
// SDOT) skip the conversion of the weights to floats: the left side is rounded
// to 8 bits instead, 32 values to a scale, as ggml's Q8_0 products do.
const builtin = @import("builtin");
const I8 = @Vector(8, i32);
const Dot = enum { none, vex, evex, sdot };
var dot_kind: Dot = .none;
const has_sdot = builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .dotprod);
/// x86 multiplies unsigned by signed, so the left side carries this offset and
/// each panel the sums that take it out again.
const OFFSET: i32 = if (builtin.cpu.arch == .x86_64) 128 else 0;

/// acc + codes · x: eight columns, four rows of the right side each.
inline fn dot4(comptime kind: Dot, acc: I8, x: u32, codes: *align(4) const [32]i8) I8 {
    const wide: @Vector(8, u32) = @splat(x);
    switch (kind) {
        .vex, .evex => return host.vnni.dot(if (kind == .vex) .vex else .evex, acc, @bitCast(wide), codes.*),
        .sdot => {
            const f = struct {
                extern fn @"llvm.aarch64.neon.sdot.v4i32.v16i8"(@Vector(4, i32), @Vector(16, i8), @Vector(16, i8)) @Vector(4, i32);
            }.@"llvm.aarch64.neon.sdot.v4i32.v16i8";
            const a: [2]@Vector(4, i32) = @bitCast(acc);
            const v: @Vector(16, i8) = @bitCast(@as(@Vector(4, u32), @splat(x)));
            return @bitCast([2]@Vector(4, i32){ f(a[0], codes[0..16].*, v), f(a[1], codes[16..32].*, v) });
        },
        .none => {
            const b: [4]u8 = @bitCast(x);
            var out: [8]i32 = acc;
            for (&out, 0..) |*o, c| for (0..4) |r| {
                const left: i32 = if (OFFSET == 0) @as(i8, @bitCast(b[r])) else b[r];
                o.* += left * codes[c * 4 + r];
            };
            return out;
        },
    }
}

fn detectDot() void {
    if (host.getenv("MADI_CPU_FLOAT") != null) return;
    if (has_sdot) dot_kind = .sdot;
    if (builtin.cpu.arch == .x86_64) dot_kind = switch (host.vnni.detect()) {
        .none => .none,
        .vex => .vex,
        .evex => .evex,
    };
}

/// 16 columns by 32 rows of the right side.
const Panel8 = extern struct {
    codes: [8][2][32]i8 align(64),
    scales: [16]f32,
    offsets: [16]i32, // -OFFSET · column sums
};
const Gemm8 = struct {
    a: [*]const f16,
    right: Q8,
    c: [*]f16,
    M: usize,
    N: usize,
    K: usize, // a multiple of 32
    mc: usize,
    nc: usize,
    after: After,
    panels: [*]Panel8, // [N/16][K/32]
    left: [*]u32, // [M][K/4], four bytes each
    scales: [*]f32, // [M][K/32]

    const ROWS = 3; // six accumulators, six sums, three broadcasts, one spare
    const DEPTH = 40; // blocks of 32: a panel of this depth fits the first cache

    const PackRight = struct {
        s: Gemm8,
        fn range(self: PackRight, lo: usize, hi: usize) void {
            const s = self.s;
            const blocks = s.K / 32;
            for (lo..hi) |j| for (0..blocks) |b| {
                const p = &s.panels[j * blocks + b];
                const width = @min(W, s.N - j * W);
                p.scales = @splat(0);
                var rows: [W]@Vector(8, u32) = @splat(@splat(0));
                for (0..width) |i| {
                    const n = j * W + i;
                    p.scales[i] = s.right.scales[n * blocks + b];
                    rows[i] = @bitCast(s.right.qs[n * s.K + b * 32 ..][0..32].*);
                }
                for (rows, 0..) |row, i| {
                    const four: [8]u32 = row;
                    for (four, 0..) |x, g| p.codes[g][i / 8][i % 8 * 4 ..][0..4].* = @bitCast(x);
                    const bytes: @Vector(32, i8) = @bitCast(row);
                    p.offsets[i] = -OFFSET * @reduce(.Add, @as(@Vector(32, i32), bytes));
                }
            };
        }
    };
    const PackLeft = struct {
        s: Gemm8,
        fn range(self: PackLeft, lo: usize, hi: usize) void {
            const s = self.s;
            const magic: V = @splat(12582912); // rounds to nearest in the low mantissa bits
            const base: @Vector(W, i32) = @splat(0x4B400000 - OFFSET);
            for (lo..hi) |m| for (0..s.K / 32) |b| {
                const x = s.a + m * s.K + b * 32;
                const v = [2]V{ load(f16, x), load(f16, x + W) };
                const peak = @reduce(.Max, @max(@abs(v[0]), @abs(v[1])));
                s.scales[m * (s.K / 32) + b] = peak / 127;
                const inverse = vec(if (peak > 0) 127 / peak else 0);
                for (v, 0..) |half, i| {
                    const q = @as(@Vector(W, i32), @bitCast(half * inverse + magic)) - base;
                    const bytes: @Vector(W, u8) = @truncate(@as(@Vector(W, u32), @bitCast(q)));
                    s.left[m * (s.K / 4) + b * 8 + i * 4 ..][0..4].* = @bitCast(bytes);
                }
            };
        }
    };

    fn micro8(comptime kind: Dot, comptime rows: usize, blocks: usize, left: [*]const u32, ld: usize, scales: [*]const f32, lds: usize, panel: [*]const Panel8, c: [*]f32, ldc: usize, add: bool) void {
        @setRuntimeSafety(false);
        const F = @Vector(8, f32);
        var sum: [rows][2]F = @splat(@splat(@splat(0)));
        if (add) inline for (0..rows) |r| inline for (0..2) |h| {
            sum[r][h] = c[r * ldc + h * 8 ..][0..8].*;
        };
        for (0..blocks) |b| {
            const p = &panel[b];
            var acc: [rows][2]I8 = undefined;
            inline for (0..rows) |r| inline for (0..2) |h| {
                acc[r][h] = p.offsets[h * 8 ..][0..8].*;
            };
            inline for (0..8) |g| inline for (0..rows) |r| {
                const x = left[r * ld + b * 8 + g];
                inline for (0..2) |h| acc[r][h] = dot4(kind, acc[r][h], x, &p.codes[g][h]);
            };
            inline for (0..rows) |r| inline for (0..2) |h| {
                const w: F = p.scales[h * 8 ..][0..8].*;
                sum[r][h] = @mulAdd(F, @as(F, @floatFromInt(acc[r][h])) * w, @splat(scales[r * lds + b]), sum[r][h]);
            };
        }
        inline for (0..rows) |r| inline for (0..2) |h| {
            c[r * ldc + h * 8 ..][0..8].* = sum[r][h];
        };
    }

    fn run(s: Gemm8, task: usize) void {
        switch (dot_kind) {
            .none => unreachable,
            .sdot => if (has_sdot) s.tile(.sdot, task),
            inline .vex, .evex => |k| if (builtin.cpu.arch == .x86_64) s.tile(k, task),
        }
    }
    fn tile(s: Gemm8, comptime kind: Dot, task: usize) void {
        const cols = std.math.divCeil(usize, s.N, s.nc) catch unreachable;
        const m0 = task / cols * s.mc;
        const n0 = task % cols * s.nc;
        const m = @min(s.mc, s.M - m0);
        const n = @min(s.nc, s.N - n0);
        const wide = std.mem.alignForward(usize, n, W);
        const acc = scratch[0].get(m * wide);
        const blocks = s.K / 32;
        var b: usize = 0;
        while (b < blocks) : (b += DEPTH) {
            const depth = @min(DEPTH, blocks - b);
            var j: usize = 0;
            while (j < n) : (j += W) {
                const panel = s.panels + (n0 + j) / W * blocks + b;
                var r: usize = 0;
                while (r < m) : (r += ROWS) switch (@min(ROWS, m - r)) {
                    inline 1...ROWS => |rows| micro8(kind, rows, depth, s.left + (m0 + r) * (s.K / 4) + b * 8, s.K / 4, s.scales + (m0 + r) * blocks + b, blocks, panel, acc.ptr + r * wide + j, wide, b > 0),
                    else => unreachable,
                };
            }
        }
        for (0..m) |r| {
            const row = acc.ptr + r * wide;
            finish(s.after, row, n0, n, wide);
            convert(f16, f32, s.c + (m0 + r) * s.N + n0, row, n);
        }
    }
};

/// Bias and GELU for one row of a tile.
fn finish(after: After, row: [*]f32, n0: usize, n: usize, wide: usize) void {
    if (after.bias) |bias| for (row[0..n], bias[n0..][0..n]) |*v, b| {
        v.* += b;
    };
    if (after.gelu) {
        var j: usize = 0;
        while (j < wide) : (j += W) store(f32, row + j, gelu(load(f32, row + j)));
    }
}

/// For the report: which 8-bit product this processor has, and the thread count.
pub fn describe() struct { []const u8, usize } {
    return .{ @tagName(dot_kind), n_threads };
}

/// Set on a thread that needs the unrounded product, as a graphics check does.
pub threadlocal var exact = false;

/// C[M][N] = A[M][K] · Q8[N][K]ᵀ.
fn product8(a: [*]const f16, right: Q8, c: [*]f16, M: usize, N: usize, K: usize, after: After) void {
    if (dot_kind == .none or exact or M == 0 or N == 0) return gemm(f16, f16, a, .{ .q8 = right }, c, M, N, K, after);
    const io = host.process.io;
    if (!serial) gemm_lock.lockUncancelable(io);
    defer if (!serial) gemm_lock.unlock(io);
    const panels = (N + W - 1) / W;
    const right_len = panels * (K / 32) * @sizeOf(Panel8) / 4;
    const store8 = (if (serial) &scratch[2] else &packed_right).get(right_len + M * (K / 4) + M * (K / 32));
    var s: Gemm8 = .{ .a = a, .right = right, .c = c, .M = M, .N = N, .K = K, .mc = 72, .nc = 384, .after = after, .panels = @ptrCast(store8.ptr), .left = @ptrCast(store8.ptr + right_len), .scales = store8.ptr + right_len + M * (K / 4) };
    ranges(panels, 4, Gemm8.PackRight{ .s = s });
    ranges(M, 8, Gemm8.PackLeft{ .s = s });
    tiles(M, N, &s.mc, &s.nc);
    parallel(((M + s.mc - 1) / s.mc) * ((N + s.nc - 1) / s.nc), s);
}

/// Shrinks the tiles until every thread has about four.
fn tiles(M: usize, N: usize, mc: *usize, nc: *usize) void {
    const wanted = (if (serial) 1 else n_threads) * 4;
    while (nc.* > 96 and ((M + mc.* - 1) / mc.*) * ((N + nc.* - 1) / nc.*) < wanted) nc.* /= 2;
    while (mc.* > 18 and ((M + mc.* - 1) / mc.*) * ((N + nc.* - 1) / nc.*) < wanted) mc.* /= 2;
}

fn gemmQ8(_: [3]u32, a: Args) void {
    product8(buf(f16, a, 1), .{ .qs = buf(i8, a, 2), .scales = buf(f16, a, 3) }, buf(f16, a, 0), num(a, 4), num(a, 5), num(a, 6), .{});
}
/// CPU only: `mul_mm_q8` followed by bias (argument 7) and, if argument 8 is
/// not zero, GELU, while the tile is still in cache.
fn gemmQ8Bias(_: [3]u32, a: Args) void {
    product8(buf(f16, a, 1), .{ .qs = buf(i8, a, 2), .scales = buf(f16, a, 3) }, buf(f16, a, 0), num(a, 4), num(a, 5), num(a, 6), .{ .bias = maybe(f32, a, 7), .gelu = num(a, 8) != 0 });
}

/// Full self-attention, heads of 64: softmax(q·kᵀ/8)·v.
const Attention = struct {
    const HD = 64;
    const ROWS = 24;
    out: [*]f16,
    q: [*]const f16,
    k: [*]const f16,
    v: [*]const f16,
    seq: usize,
    wide: usize, // seq rounded up to a whole vector
    nh: usize,
    keys: [*]f32, // [nh][wide/16][64][16]
    values: [*]f32, // [nh][4][wide][16]

    const Prepare = struct {
        s: Attention,
        fn run(self: Prepare, h: usize) void {
            const s = self.s;
            const d = s.nh * HD;
            const plain = scratch[1].get(s.wide * HD);
            @memset(plain[s.seq * HD ..], 0);
            for (0..s.seq) |t| convert(f32, f16, plain.ptr + t * HD, s.k + t * d + h * HD, HD);
            const right: Right = .{ .f32t = .{ .p = plain.ptr, .ld = HD } };
            for (0..s.wide / W) |j| right.pack(s.keys + (h * s.wide + j * W) * HD, j * W, s.wide, HD);
            for (0..HD / W) |j| for (0..s.seq) |t| {
                store(f32, s.values + ((h * HD + j * W) * s.wide) + t * W, load(f16, s.v + t * d + h * HD + j * W));
            };
        }
    };

    fn run(s: Attention, task: usize) void {
        const h = task % s.nh;
        const t0 = task / s.nh * ROWS;
        const n = @min(ROWS, s.seq - t0);
        const d = s.nh * HD;
        var q: [ROWS * HD]f32 align(64) = undefined;
        for (0..n) |r| {
            convert(f32, f16, q[r * HD ..].ptr, s.q + (t0 + r) * d + h * HD, HD);
            for (q[r * HD ..][0..HD]) |*x| x.* *= 0.125;
        }
        const scores = scratch[1].get(ROWS * s.wide);
        for (0..s.wide / W) |j| {
            var r: usize = 0;
            while (r < n) : (r += MR)
                microRows(@min(MR, n - r), HD, q[r * HD ..].ptr, HD, s.keys + (h * s.wide + j * W) * HD, scores.ptr + r * s.wide + j * W, s.wide, false);
        }
        var inv: [ROWS]f32 = undefined;
        for (0..n) |r| inv[r] = 1 / (softmaxTop(scores[r * s.wide ..][0..s.wide], s.seq) + 1e-6);
        var o: [ROWS * HD]f32 align(64) = undefined;
        for (0..HD / W) |j| {
            var r: usize = 0;
            while (r < n) : (r += MR)
                microRows(@min(MR, n - r), s.seq, scores.ptr + r * s.wide, s.wide, s.values + (h * HD + j * W) * s.wide, o[r * HD + j * W ..].ptr, HD, false);
        }
        for (0..n) |r| {
            for (o[r * HD ..][0..HD]) |*x| x.* *= inv[r];
            convert(f16, f32, s.out + (t0 + r) * d + h * HD, o[r * HD ..].ptr, HD);
        }
    }

    var store_kv: Pool = .{};
    var lock: std.Io.Mutex = .init;
    fn kernel(_: [3]u32, a: Args) void {
        const seq = num(a, 4);
        const nh = num(a, 6);
        std.debug.assert(num(a, 5) == HD);
        const wide = std.mem.alignForward(usize, seq, W);
        const io = host.process.io;
        lock.lockUncancelable(io);
        defer lock.unlock(io);
        const kv = store_kv.get(2 * nh * HD * wide);
        const s = Attention{ .out = buf(f16, a, 0), .q = buf(f16, a, 1), .k = buf(f16, a, 2), .v = buf(f16, a, 3), .seq = seq, .wide = wide, .nh = nh, .keys = kv.ptr, .values = kv.ptr + nh * HD * wide };
        parallel(nh, Prepare{ .s = s });
        parallel(nh * ((seq + ROWS - 1) / ROWS), s);
    }
};

/// s[i] = e^(s[i] - max), zero from `n` on. `s` is a whole number of vectors.
/// Returns the sum.
fn softmaxTop(s: []f32, n: usize) f32 {
    for (s[n..]) |*x| x.* = -std.math.inf(f32);
    var top: V = @splat(-std.math.inf(f32));
    var i: usize = 0;
    while (i < s.len) : (i += W) top = @max(top, load(f32, s.ptr + i));
    const m = vec(@reduce(.Max, top));
    var sum: V = @splat(0);
    i = 0;
    while (i < s.len) : (i += W) {
        const e = exp(load(f32, s.ptr + i) - m);
        sum += e;
        store(f32, s.ptr + i, e);
    }
    return @reduce(.Add, sum);
}

// Decoder attention: one query row, one head at a time.
fn Heads(comptime T: type) type {
    return struct {
        out: [*]f32, // [rows][nh*hd]
        q: [*]const f32,
        k: [*]const T, // [..][kvd]
        v: [*]const T,
        kv_step: usize = 0, // keys/values between rows (one cache per slot)
        len0: usize,
        len_step: usize = 0, // causal rows see one more position each
        hd: usize,
        kvd: usize,
        nkv: usize,
        nh: usize,
        scores: ?[*]f32 = null, // [nh][len]

        fn range(s: @This(), lo: usize, hi: usize) void {
            for (lo..hi) |i| s.head(i / s.nh, i % s.nh);
        }
        fn head(s: @This(), row: usize, h: usize) void {
            const n = s.len0 + row * s.len_step;
            const at = h * s.nkv / s.nh * s.hd + row * s.kv_step;
            const q = s.q + (row * s.nh + h) * s.hd;
            const sc = scratch[1].get(std.mem.alignForward(usize, n, W));
            const scale = 1 / @sqrt(@as(f32, @floatFromInt(s.hd)));
            for (0..n) |t| sc[t] = dot(T, s.k + t * s.kvd + at, q, s.hd) * scale;
            const inv = 1 / softmaxTop(sc, n);
            for (sc[0..n]) |*x| x.* *= inv;
            if (s.scores) |out| @memcpy(out[h * n ..][0..n], sc[0..n]);
            const o = s.out + (row * s.nh + h) * s.hd;
            var j: usize = 0;
            while (j < s.hd) : (j += 2 * W) {
                var acc: [2]V = @splat(@splat(0));
                for (0..n) |t| inline for (0..2) |i| {
                    acc[i] = @mulAdd(V, vec(sc[t]), load(T, s.v + t * s.kvd + at + j + i * W), acc[i]);
                };
                inline for (0..2) |i| store(f32, o + j + i * W, acc[i]);
            }
        }
        fn go(s: @This(), rows: usize) void {
            std.debug.assert(s.hd % (2 * W) == 0);
            const last = s.len0 + rows * s.len_step;
            ranges(rows * s.nh, 1 + 512 / last, s);
        }
    };
}
fn selfAttention(_: [3]u32, a: Args) void {
    (Heads(f32){ .out = buf(f32, a, 0), .q = buf(f32, a, 1), .k = buf(f32, a, 2), .v = buf(f32, a, 3), .len0 = buf(u32, a, 4)[0] + 1, .hd = num(a, 5), .kvd = num(a, 6), .nkv = num(a, 7), .nh = num(a, 8) }).go(1);
}
fn causalRows(grid: [3]u32, a: Args) void {
    const nh = num(a, 8);
    (Heads(f32){ .out = buf(f32, a, 0), .q = buf(f32, a, 1), .k = buf(f32, a, 2), .v = buf(f32, a, 3), .len0 = num(a, 4) + 1, .len_step = 1, .hd = num(a, 5), .kvd = num(a, 6), .nkv = num(a, 7), .nh = nh }).go(grid[0] / nh);
}
fn cross(a: Args) Heads(f16) {
    return .{ .out = buf(f32, a, 0), .q = buf(f32, a, 1), .k = buf(f16, a, 2), .v = buf(f16, a, 3), .len0 = num(a, 4), .hd = num(a, 5), .kvd = num(a, 6), .nkv = num(a, 7), .nh = num(a, 8) };
}
fn crossAttention(_: [3]u32, a: Args) void {
    var s = cross(a);
    if (num(a, 10) != 0) s.scores = buf(f32, a, 9);
    s.go(1);
}
fn crossRows(grid: [3]u32, a: Args) void {
    const s = cross(a);
    s.go(grid[0] / s.nh);
}
fn crossBatch(grid: [3]u32, a: Args) void {
    var s = cross(a);
    s.kv_step = s.len0 * s.kvd;
    s.go(grid[0] / s.nh);
}

/// Copies this layer's alignment heads into their planes for word timestamps.
fn accumulate(_: [3]u32, a: Args) void {
    const tok = buf(u32, a, 2)[0];
    const seq = num(a, 5);
    const stride = num(a, 8);
    var plane = num(a, 4);
    for (0..num(a, 6)) |h| {
        if (num(a, 3) >> @intCast(h) & 1 == 0) continue;
        const row = (plane * num(a, 7) + tok) * stride;
        @memcpy(buf(f32, a, 0)[row..][0..seq], buf(f32, a, 1)[h * seq ..][0..seq]);
        plane += 1;
    }
}

// Q8 matrix × vector: the decoder's projections and the vocabulary head.
fn dotQ8(w: Q8, x: [*]const f32, row: usize, k: usize) f32 {
    const qs = w.qs + row * k;
    const scales = w.scales + row * (k / 32);
    var total: V = @splat(0);
    for (0..k / 32) |b| {
        var acc: V = @splat(0);
        inline for (0..2) |i| {
            const q: @Vector(W, i8) = qs[b * 32 + i * W ..][0..W].*;
            acc = @mulAdd(V, @as(V, @floatFromInt(@as(@Vector(W, i32), q))), load(f32, x + b * 32 + i * W), acc);
        }
        total = @mulAdd(V, acc, vec(scales[b]), total);
    }
    return @reduce(.Add, total);
}
fn Gemv(comptime kind: enum { plain, bias, gelu, residual }) type {
    return struct {
        out: [*]f32,
        w: Q8,
        x: [*]const f32,
        bias: ?[*]const f32,
        k: usize,
        fn range(s: @This(), lo: usize, hi: usize) void {
            for (lo..hi) |n| {
                const v = dotQ8(s.w, s.x, n, s.k) + if (s.bias) |b| b[n] else 0;
                s.out[n] = if (kind == .residual) s.out[n] + v else v;
            }
            if (kind == .gelu) for (s.out[lo..hi]) |*v| {
                v.* = gelu(vec(v.*))[0];
            };
        }
        fn run(_: [3]u32, a: Args) void {
            const i: usize = if (kind == .plain) 4 else 5;
            const k = num(a, i + 1);
            ranges(num(a, i), 1 + 65536 / k, @This(){ .out = buf(f32, a, 0), .w = .{ .qs = buf(i8, a, 1), .scales = buf(f16, a, 2) }, .x = buf(f32, a, 3), .bias = if (kind == .plain) null else buf(f32, a, 4), .k = k });
        }
    };
}
const Qkv = struct {
    a: Args,
    d: usize,
    fn range(s: Qkv, lo: usize, hi: usize) void {
        const w = Q8{ .qs = buf(i8, s.a, 1), .scales = buf(f16, s.a, 2) };
        const at = buf(u32, s.a, 8)[0] * s.d;
        for (lo..hi) |n| {
            const v = dotQ8(w, buf(f32, s.a, 3), n, s.d);
            const i = n % s.d;
            switch (n / s.d) {
                0 => buf(f32, s.a, 0)[i] = v + buf(f32, s.a, 4)[i],
                1 => buf(f32, s.a, 6)[at + i] = v,
                else => buf(f32, s.a, 7)[at + i] = v + buf(f32, s.a, 5)[i],
            }
        }
    }
    fn run(_: [3]u32, a: Args) void {
        ranges(3 * num(a, 9), 64, Qkv{ .a = a, .d = num(a, 9) });
    }
};
fn qkvRows(_: [3]u32, a: Args) void {
    const d = num(a, 6);
    for (0..num(a, 8)) |m| {
        const row = buf(f32, a, 1) + m * 3 * d;
        const at = (num(a, 7) + m) * d;
        for (0..d) |i| {
            buf(f32, a, 0)[m * d + i] = row[i] + buf(f32, a, 2)[i];
            buf(f32, a, 4)[at + i] = row[d + i];
            buf(f32, a, 5)[at + i] = row[2 * d + i] + buf(f32, a, 3)[i];
        }
    }
}

fn embed(out: [*]f32, qs: [*]const i8, scales: [*]const f16, tok: usize, d: usize) void {
    for (0..d) |i| out[i] = @as(f32, @floatFromInt(qs[tok * d + i])) * scales[tok * (d / 32) + i / 32];
}
fn embedToken(_: [3]u32, a: Args) void {
    embed(buf(f32, a, 0), buf(i8, a, 1), buf(f16, a, 2), buf(u32, a, 3)[0], num(a, 4));
}
fn embedAtPos(_: [3]u32, a: Args) void {
    embed(buf(f32, a, 0), buf(i8, a, 1), buf(f16, a, 2), buf(u32, a, 3)[buf(u32, a, 4)[0]], num(a, 5));
}
fn embedRows(_: [3]u32, a: Args) void {
    const d = num(a, 5);
    for (0..num(a, 7)) |m| {
        const out = buf(f32, a, 0) + m * d;
        embed(out, buf(i8, a, 1), buf(f16, a, 2), buf(u32, a, 3)[m], d);
        for (out[0..d], (buf(f32, a, 4) + (num(a, 6) + m) * d)[0..d]) |*o, p| o.* += p;
    }
}
fn addPos(_: [3]u32, a: Args) void {
    const d = num(a, 3);
    for (buf(f32, a, 0)[0..d], (buf(f32, a, 1) + buf(u32, a, 2)[0] * d)[0..d]) |*o, p| o.* += p;
}
fn step(_: [3]u32, a: Args) void {
    buf(u32, a, 0)[0] += 1;
}
fn residual(_: [3]u32, a: Args) void {
    const n = num(a, 2);
    for (buf(f32, a, 0)[0..n], buf(f32, a, 1)[0..n]) |*x, y| x.* += y;
}
fn storeKv(_: [3]u32, a: Args) void {
    const d = num(a, 2);
    @memcpy((buf(f32, a, 0) + buf(u32, a, 3)[0] * d)[0..d], buf(f32, a, 1)[0..d]);
}

// Token choice. Constants as in graph_helpers.metal.
const VOCAB = 51866;
const EOT = 50257;
const TS0 = 50365;
const NEG: f32 = -3.4e38;

fn argmaxConf(_: [3]u32, a: Args) void {
    const logits = buf(f32, a, 0)[0..VOCAB];
    var best: usize = 0;
    for (logits, 0..) |v, i| {
        if (v > logits[best]) best = i;
    }
    var sum: f32 = 0;
    for (logits) |v| {
        if (v > logits[best] - 60) sum += @exp(v - logits[best]);
    }
    const cur = buf(u32, a, 3)[0];
    if (cur < num(a, 4)) {
        buf(u32, a, 1)[cur] = @intCast(best);
        buf(f32, a, 2)[cur] = 1 / sum;
    }
}
fn suppress(_: [3]u32, a: Args) void {
    for (buf(u32, a, 1)[0..num(a, 2)]) |t| {
        if (t < VOCAB) buf(f32, a, 0)[t] = NEG;
    }
}
/// Bans a fourth equal token, the end of an n-gram repeated within the last 16
/// tokens, and a blank or empty start.
fn banLoops(a: Args, below: u32) void {
    const logits = buf(f32, a, 0);
    const past = buf(u32, a, 1);
    const now: usize = buf(u32, a, 3)[0];
    const begin = num(a, 4);
    const n = num(a, 5);
    if (now >= begin + 3 and past[now - 1] == past[now - 2] and past[now - 2] == past[now - 3]) logits[past[now - 1]] = NEG;
    if (n >= 2 and now >= begin + n) {
        var j = if (now > begin + 16) now - 16 else begin;
        while (j + n <= now) : (j += 1) {
            const next = past[j + n - 1];
            if (next < below and std.mem.eql(u32, past[j..][0 .. n - 1], past[now - (n - 1) ..][0 .. n - 1])) logits[next] = NEG;
        }
    }
    if (now < begin + 4) {
        logits[220] = NEG;
        logits[EOT] = NEG;
    }
}
fn filterPlain(_: [3]u32, a: Args) void {
    banLoops(a, VOCAB);
    @memset(buf(f32, a, 0)[EOT + 1 .. VOCAB], NEG);
}
fn filterTimestamps(_: [3]u32, a: Args) void {
    const logits = buf(f32, a, 0);
    const past = buf(u32, a, 1);
    const now: usize = buf(u32, a, 3)[0];
    const begin = num(a, 4);
    @memset(logits[EOT + 1 .. TS0], NEG);
    banLoops(a, TS0);
    const last = now > begin and past[now - 1] >= TS0;
    const before = now > begin + 1 and past[now - 2] >= TS0;
    var latest: usize = 0;
    var p = now;
    while (p > begin) : (p -= 1) if (past[p - 1] >= TS0) {
        latest = past[p - 1];
        break;
    };
    if (now == begin or (last and !before)) @memset(logits[0..EOT], NEG);
    if (last and before) {
        @memset(logits[TS0..VOCAB], NEG);
    } else {
        const floor = if (latest < TS0) TS0 else if (last) latest else latest + 1;
        @memset(logits[TS0..@min(floor, VOCAB)], NEG);
        if (now == begin) @memset(logits[TS0 + 51 .. VOCAB], NEG);
    }
    // A timestamp wins when all of them together outweigh the best text token.
    var text: f32 = -std.math.inf(f32);
    for (logits[0..TS0]) |v| text = @max(text, v);
    var top: f32 = -std.math.inf(f32);
    for (logits[TS0..VOCAB]) |v| top = @max(top, v);
    var mass: f32 = 0;
    if (top > NEG * 0.5) for (logits[TS0..VOCAB]) |v| {
        if (v > NEG * 0.5) mass += @exp(v - top);
    };
    if (top + @log(mass + 1e-30) > text) @memset(logits[0..TS0], NEG);
}

/// Rotary position embedding of the speaker model (diar_ops.metal).
fn rope(_: [3]u32, a: Args) void {
    const t_count = num(a, 5);
    const d = num(a, 7);
    const q = buf(f16, a, 1);
    const k = buf(f16, a, 2);
    const v = buf(f16, a, 3);
    for (0..num(a, 6)) |t| {
        const o = t * d;
        if (t >= t_count) {
            for ([_][*]f16{ q, k, v }) |x| @memset(x[o..][0..d], 0);
            continue;
        }
        const row = buf(f16, a, 0) + t * 3 * d;
        const rot = buf([2]f32, a, 4) + t * 32;
        var h: usize = 0;
        while (h < d) : (h += 64) for (0..32) |j| for ([_][*]f16{ q, k }, 0..) |x, which| {
            const lo: f32 = row[which * d + h + j];
            const hi: f32 = row[which * d + h + j + 32];
            x[o + h + j] = @floatCast(lo * rot[j][0] - hi * rot[j][1]);
            x[o + h + j + 32] = @floatCast(lo * rot[j][1] + hi * rot[j][0]);
        };
        @memcpy(v[o..][0..d], row[2 * d ..][0..d]);
    }
}

fn unused(_: [3]u32, _: Args) void {
    unreachable; // resolved by decoder.zig, called by nobody
}

const kernels = std.StaticStringMap(Kernel).initComptime(.{
    .{ "im2col_f16", Im2col.run },
    .{ "gelu_transpose", GeluTranspose.run },
    .{ "gelu_pos", GeluPos.run },
    .{ "layer_norm_f16", layerNorm(f16) },
    .{ "layer_norm", layerNorm(f32) },
    .{ "bias_res_ln_f16", residualNorm(f16) },
    .{ "bias_res_ln", residualNorm(f32) },
    .{ "bias_add_f16", biasAdd(f16) },
    .{ "bias_add", biasAdd(f32) },
    .{ "gelu_f16", geluInPlace(f16) },
    .{ "gelu_f32", geluInPlace(f32) },
    .{ "cvt_f16_f32", cast(f32, f16) },
    .{ "cvt_f32_f16", cast(f16, f32) },
    .{ "dequant_q8_f16", Dequantize.run },
    .{ "mul_mm_q8", gemmQ8 },
    .{ "cpu_gemm_q8_bias", gemmQ8Bias },
    .{ "flash_attention_enc_f16", Attention.kernel },
    .{ "gpu_attention", selfAttention },
    .{ "causal_attention_rows", causalRows },
    .{ "flash_cross_attn_f16kv", crossAttention },
    .{ "flash_cross_attn_f16kv_rows", crossRows },
    .{ "flash_cross_attn_f16kv_batched", crossBatch },
    .{ "ca_accumulate", accumulate },
    .{ "gemv_q8", Gemv(.plain).run },
    .{ "logit_gemv_q8", Gemv(.plain).run },
    .{ "gemv_q8_bias", Gemv(.bias).run },
    .{ "gemv_q8_bias_gelu", Gemv(.gelu).run },
    .{ "gemv_q8_bias_res", Gemv(.residual).run },
    .{ "gemv_q8_qkv", Qkv.run },
    .{ "qkv_bias_store_rows", qkvRows },
    .{ "gpu_emb_lookup_q8", embedToken },
    .{ "emb_lookup_indirect_q8", embedAtPos },
    .{ "emb_pe_rows_q8", embedRows },
    .{ "pos_embed_add_indirect", addPos },
    .{ "step_advance", step },
    .{ "gpu_residual", residual },
    .{ "gpu_kv_store", storeKv },
    .{ "argmax_conf", argmaxConf },
    .{ "suppress_list", suppress },
    .{ "logit_filter_indirect", filterPlain },
    .{ "ts_rules_indirect", filterTimestamps },
    .{ "rope_split_qkv", rope },
    .{ "gpu_emb_lookup", unused },
    .{ "extract_ca_head_f16kv", unused },
});

pub fn getFunction(name: []const u8) Error!c_int {
    return @intCast(kernels.getIndex(name) orelse return error.FunctionNotFound);
}
pub fn dispatch(id: c_int, grid: [3]u32, args: Args) void {
    kernels.values()[@intCast(id)](grid, args);
}
