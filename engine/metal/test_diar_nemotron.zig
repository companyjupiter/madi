// test_diar_nemotron.zig — stream a WAV through the Nemotron 3 Diarization port,
// report speed, and compare with NVIDIA's runtime when a reference is given.
//
//   test_diar_nemotron MODEL.gguf AUDIO.wav [REF.probs|-] [OUT.rttm] [OUT.probs]
//
// AUDIO: 16 kHz mono 16-bit. REF comes from bench/nemotron/nemo_stream.c run
// with the same geometry. Geometry: DIAR_CHUNK, DIAR_RIGHT, DIAR_FIFO,
// DIAR_CACHE, DIAR_UPDATE (80 ms frames).
//
// Only the first JUDGED seconds decide pass or fail. After that the speaker
// cache may keep a different frame for a tiny difference and the two runs part:
// NVIDIA's runtime does the same against itself when the input changes by
// ±1 LSB (PORT_NEMOTRON.md). Judge long recordings by their DER instead.
const std = @import("std");
const host = @import("host.zig");
const mtl = @import("metal_backend.zig");
const mel = @import("mel.zig");
const nemo = @import("diar_nemotron.zig");
const metallib align(16) = @embedFile("whisper.metallib").*;

const JUDGED = 240;

fn knob(name: []const u8, default: usize) !usize {
    return if (host.getenv(name)) |v| std.fmt.parseInt(usize, v, 10) else default;
}

pub fn main(init: std.process.Init) !void {
    host.initialize(init);
    const a = std.heap.c_allocator;
    var args = init.minimal.args.iterate();
    _ = args.next();
    const model_path = args.next() orelse return error.Usage;
    const wav_path = args.next() orelse return error.Usage;
    const ref_path = args.next() orelse "-";
    const rttm_path = args.next();
    const probs_path = args.next();
    var stdout = host.stdoutWriter();
    const out = &stdout.interface;

    const defaults = nemo.state.Geometry{};
    const geo = nemo.state.Geometry{
        .chunk = try knob("DIAR_CHUNK", defaults.chunk),
        .right = try knob("DIAR_RIGHT", defaults.right),
        .fifo = try knob("DIAR_FIFO", defaults.fifo),
        .cache = try knob("DIAR_CACHE", defaults.cache),
        .update = try knob("DIAR_UPDATE", defaults.update),
    };
    try mtl.init();
    try mtl.loadLibrary(&metallib);
    var t = host.Timer.start();
    const model = try nemo.Model.load(a, model_path, geo);
    const load_ms = ms(t.lap());

    const wav = try host.readFile(u8, a, wav_path, 2 << 30);
    const pcm = try a.alloc(f32, wav.len / 2 + mel.CHUNK_SAMPLES);
    var n: usize = 0;
    while (true) { // the reader returns at most 30 s at a time
        const got = mel.loadWavChunk(wav, n, pcm[n..]);
        if (got == 0) break;
        n += got;
    }

    var s = try nemo.Stream.init(a, model, geo);
    var steps = std.ArrayList(f64).empty;
    var total: f64 = 0;
    var i: usize = 0;
    while (i < n) : (i += 1280) {
        const before = s.probs.items.len;
        _ = t.lap();
        try s.push(pcm[i..@min(n, i + 1280)]);
        const d = ms(t.lap());
        total += d;
        if (s.probs.items.len > before) try steps.append(a, d);
    }
    try s.finish();
    total += ms(t.lap());
    std.mem.sortUnstable(f64, steps.items, {}, std.sort.asc(f64));
    const audio_s = @as(f64, @floatFromInt(n)) / 16000;
    const k = steps.items.len;
    if (k == 0) return error.AudioTooShort;
    try out.print("audio={d:.0}s frames={d} load={d:.0}ms rtfx={d:.1} step_ms p50={d:.1} p95={d:.1} max={d:.1}\n", .{ audio_s, s.probs.items.len, load_ms, audio_s * 1000 / total, steps.items[k / 2], steps.items[k * 95 / 100], steps.items[k - 1] });

    if (rttm_path) |p| {
        var segs = std.ArrayList(nemo.state.Segment).empty;
        try nemo.state.segments(a, s.probs.items, .{}, &segs);
        const f = try host.createFile(p);
        defer f.close(host.process.io);
        var w = f.writerStreaming(host.process.io, &.{});
        const id = std.fs.path.stem(p);
        for (segs.items) |g| try w.interface.print("SPEAKER {s} 1 {d:.3} {d:.3} <NA> <NA> spk{d} <NA> <NA>\n", .{ id, g.t0, g.t1 - g.t0, g.spk });
    }

    if (probs_path) |p| {
        const f = try host.createFile(p);
        defer f.close(host.process.io);
        const head = [_]i32{ 0, @intCast(s.probs.items.len), nemo.N_SPK };
        try f.writeStreamingAll(host.process.io, std.mem.asBytes(&head));
        try f.writeStreamingAll(host.process.io, std.mem.asBytes(&@as(f64, nemo.state.SEC_PER_FRAME)));
        try f.writeStreamingAll(host.process.io, std.mem.sliceAsBytes(s.probs.items));
    }

    if (std.mem.eql(u8, ref_path, "-")) return;
    // i32 start, frames, speakers; f64 seconds per frame; f32 probabilities
    const ref = try host.readFile(u8, a, ref_path, 1 << 30);
    if (std.mem.readInt(i32, ref[0..4], .little) != 0 or std.mem.readInt(i32, ref[8..12], .little) != nemo.N_SPK) return error.BadReference;
    const rn: usize = @intCast(std.mem.readInt(i32, ref[4..8], .little));
    if (rn != s.probs.items.len) {
        try out.print("FAIL frames: ours={d} reference={d}\n", .{ s.probs.items.len, rn });
        std.process.exit(1);
    }
    var judged: Difference = .{};
    var whole: Difference = .{};
    var worst: f32 = 0;
    var worst_at: usize = 0;
    for (s.probs.items, 0..) |row, r| for (row, 0..) |p, c| {
        const q: f32 = @bitCast(std.mem.readInt(u32, ref[20 + (r * nemo.N_SPK + c) * 4 ..][0..4], .little));
        whole.add(p, q);
        if (r < JUDGED * 100) judged.add(p, q);
        if (@abs(p - q) > worst) {
            worst = @abs(p - q);
            worst_at = r;
        }
    };
    const ok = judged.mean() < 2e-3 and judged.flipRate() < 1e-3;
    try out.print("{s} vs reference, first {d} s: mean|dp|={e:.2} flips@0.5={d}/{d}\n", .{ if (ok) "OK" else "FAIL", JUDGED, judged.mean(), judged.flips, judged.cells });
    try out.print("whole file: mean|dp|={e:.2} max|dp|={d:.3}@{d:.2}s flips@0.5={d}/{d}\n", .{ whole.mean(), worst, @as(f64, @floatFromInt(worst_at)) / 100, whole.flips, whole.cells });
    if (!ok) std.process.exit(1);
}

const Difference = struct {
    sum: f64 = 0,
    flips: usize = 0,
    cells: usize = 0,

    fn add(d: *Difference, p: f32, q: f32) void {
        d.sum += @abs(p - q);
        d.flips += @intFromBool((p > 0.5) != (q > 0.5));
        d.cells += 1;
    }
    fn mean(d: Difference) f64 {
        return d.sum / @as(f64, @floatFromInt(@max(1, d.cells)));
    }
    fn flipRate(d: Difference) f64 {
        return @as(f64, @floatFromInt(d.flips)) / @as(f64, @floatFromInt(@max(1, d.cells)));
    }
};

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}
