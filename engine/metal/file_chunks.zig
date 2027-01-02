const std = @import("std");

// A recording is decoded in windows of at most 30 s. A window that ends in the
// middle of a sentence loses that sentence: the model closes on the last
// complete one and the cut-off tail is never decoded (measured on 7–13 minute
// Korean recordings: 21% of the speech, all of it at window tails). So a
// window ends in a pause when its last seconds hold one, and where they are
// quietest when background noise fills every pause.

pub const SAMPLE_RATE: usize = 16000;
pub const FRAME: usize = 320; // 20 ms
pub const WINDOW_FRAMES: usize = 30 * SAMPLE_RATE / FRAME;
// A cut earlier than this makes more windows than the pause is worth.
pub const EARLIEST_CUT_FRAMES: usize = 18 * SAMPLE_RATE / FRAME;
pub const PAUSE_FRAMES: usize = 15; // 0.3 s
// A frame is quiet below this share of the recording's speech level.
pub const QUIET_RATIO: f32 = 0.12;

/// Root mean square of each whole 20 ms frame. Returns the frames written.
pub fn frameRms(samples: []const f32, out: []f32) usize {
    const n = @min(samples.len / FRAME, out.len);
    for (0..n) |i| {
        var sum: f32 = 0;
        for (samples[i * FRAME ..][0..FRAME]) |x| sum += x * x;
        out[i] = @sqrt(sum / @as(f32, @floatFromInt(FRAME)));
    }
    return n;
}

/// The loudness that three quarters of the sounding frames stay under. Digital
/// silence is left out so that long muted stretches do not lower it.
pub fn speechLevel(alloc: std.mem.Allocator, rms: []const f32) !f32 {
    var sounding = std.ArrayList(f32).empty;
    defer sounding.deinit(alloc);
    for (rms) |x| if (x > 0) try sounding.append(alloc, x);
    if (sounding.items.len == 0) return 0;
    std.mem.sort(f32, sounding.items, {}, std.sort.asc(f32));
    return sounding.items[sounding.items.len * 3 / 4];
}

/// Where the window that starts at `start` ends, as a frame index. The latest
/// pause in the window's last 12 s, cut at its middle. Without one, the middle
/// of the quietest 0.3 s there: noise louder than QUIET_RATIO hides a pause
/// from the first rule, but speech on top of the noise is still louder.
pub fn cutFrame(rms: []const f32, start: usize, level: f32) usize {
    const end = start + WINDOW_FRAMES;
    if (end > rms.len) return end;
    const earliest = start + EARLIEST_CUT_FRAMES;
    const quiet = QUIET_RATIO * level;
    var i = end;
    var run: usize = 0;
    while (i > earliest) {
        i -= 1;
        run = if (rms[i] < quiet) run + 1 else 0;
        if (run < PAUSE_FRAMES) continue;
        var first = i;
        while (first > earliest and rms[first - 1] < quiet) first -= 1;
        return (first + i + run) / 2;
    }
    return quietest(rms[earliest..end]) + earliest;
}

/// The middle of the PAUSE_FRAMES with the least energy; the latest on a tie.
fn quietest(rms: []const f32) usize {
    var least: f32 = std.math.inf(f32);
    var middle: usize = 0;
    for (0..rms.len - PAUSE_FRAMES + 1) |i| {
        var energy: f32 = 0;
        for (rms[i..][0..PAUSE_FRAMES]) |x| energy += x * x;
        if (energy > least) continue;
        least = energy;
        middle = i + PAUSE_FRAMES / 2;
    }
    return middle;
}

/// The sample at which each window starts. The last window takes what is left.
pub fn planStarts(alloc: std.mem.Allocator, rms: []const f32, total_samples: usize) ![]usize {
    var starts = std.ArrayList(usize).empty;
    errdefer starts.deinit(alloc);
    const level = try speechLevel(alloc, rms);
    var start: usize = 0;
    try starts.append(alloc, 0);
    while (total_samples - start > WINDOW_FRAMES * FRAME) {
        start = cutFrame(rms, start / FRAME, level) * FRAME;
        try starts.append(alloc, start);
    }
    return starts.toOwnedSlice(alloc);
}

/// The grid used before pauses were looked for: a window every 30 s.
pub fn fixedStarts(alloc: std.mem.Allocator, total_samples: usize) ![]usize {
    const window = WINDOW_FRAMES * FRAME;
    const n = if (total_samples <= window) 1 else (total_samples + window - 1) / window;
    const starts = try alloc.alloc(usize, n);
    for (starts, 0..) |*s, i| s.* = i * window;
    return starts;
}

const testing = std.testing;

// Speech at 0.1 with a pause (digital near-silence) over [from, to) seconds.
fn recording(alloc: std.mem.Allocator, seconds: usize, pauses: []const [2]f32) ![]f32 {
    const rms = try alloc.alloc(f32, seconds * SAMPLE_RATE / FRAME);
    @memset(rms, 0.1);
    for (pauses) |p| {
        const a: usize = @intFromFloat(p[0] * 50);
        const b: usize = @intFromFloat(p[1] * 50);
        @memset(rms[a..b], 0.001);
    }
    return rms;
}

test "a window ends in the pause before the 30 s mark, not inside the sentence" {
    const rms = try recording(testing.allocator, 70, &.{ .{ 26.0, 26.6 }, .{ 52.0, 52.6 } });
    defer testing.allocator.free(rms);
    const starts = try planStarts(testing.allocator, rms, 70 * SAMPLE_RATE);
    defer testing.allocator.free(starts);
    // Middle of each pause: 26.3 s, then 52.3 s (inside the second window's last 12 s).
    try testing.expectEqualSlices(usize, &.{ 0, 26 * SAMPLE_RATE + 4800, 52 * SAMPLE_RATE + 4800 }, starts);
}

test "of several pauses the latest one is taken" {
    const rms = try recording(testing.allocator, 40, &.{ .{ 20.0, 20.5 }, .{ 24.0, 24.5 }, .{ 28.0, 28.5 } });
    defer testing.allocator.free(rms);
    const level = try speechLevel(testing.allocator, rms);
    try testing.expectEqual(@as(usize, 28 * 50 + 12), cutFrame(rms, 0, level));
}

test "noise that fills the pauses does not hide them" {
    // The pause at 24 s sits at 0.4 of the speech level, far above QUIET_RATIO.
    const rms = try recording(testing.allocator, 70, &.{});
    defer testing.allocator.free(rms);
    @memset(rms[24 * 50 .. 24 * 50 + 25], 0.04);
    const level = try speechLevel(testing.allocator, rms);
    const cut = cutFrame(rms, 0, level);
    try testing.expect(cut >= 24 * 50 + 7 and cut <= 24 * 50 + 18); // all 0.3 s inside it
}

test "a short gap is better than none" {
    // 0.1 s between two sentences spoken in one breath.
    const rms = try recording(testing.allocator, 40, &.{.{ 21.0, 21.1 }});
    defer testing.allocator.free(rms);
    const level = try speechLevel(testing.allocator, rms);
    const cut = cutFrame(rms, 0, level);
    try testing.expect(cut >= 21 * 50 - 3 and cut <= 21 * 50 + 8);
}

test "a real pause wins over a quieter but shorter gap" {
    const rms = try recording(testing.allocator, 40, &.{.{ 20.0, 20.4 }});
    defer testing.allocator.free(rms);
    @memset(rms[28 * 50 .. 28 * 50 + 5], 0); // 0.1 s of digital silence
    const level = try speechLevel(testing.allocator, rms);
    try testing.expectEqual(@as(usize, 20 * 50 + 10), cutFrame(rms, 0, level));
}

test "a pause before the last 12 s is not used" {
    const rms = try recording(testing.allocator, 40, &.{.{ 10.0, 11.0 }});
    defer testing.allocator.free(rms);
    const level = try speechLevel(testing.allocator, rms);
    try testing.expect(cutFrame(rms, 0, level) >= EARLIEST_CUT_FRAMES);
}

test "sound of one loudness keeps windows close to 30 s" {
    const rms = try recording(testing.allocator, 95, &.{});
    defer testing.allocator.free(rms);
    const level = try speechLevel(testing.allocator, rms);
    try testing.expectEqual(WINDOW_FRAMES - PAUSE_FRAMES + PAUSE_FRAMES / 2, cutFrame(rms, 0, level));
}

test "a recording of at most 30 s is one window" {
    const rms = try recording(testing.allocator, 30, &.{.{ 25.0, 26.0 }});
    defer testing.allocator.free(rms);
    const starts = try planStarts(testing.allocator, rms, 30 * SAMPLE_RATE);
    defer testing.allocator.free(starts);
    try testing.expectEqualSlices(usize, &.{0}, starts);
}

test "every window is at most 30 s and the plan ends" {
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    const rms = try testing.allocator.alloc(f32, 600 * 50);
    defer testing.allocator.free(rms);
    for (rms) |*x| x.* = if (r.float(f32) < 0.2) 0.0005 else 0.02 + 0.2 * r.float(f32);
    const total = 600 * SAMPLE_RATE - 123;
    const starts = try planStarts(testing.allocator, rms, total);
    defer testing.allocator.free(starts);
    for (starts[1..], starts[0 .. starts.len - 1]) |b, a| {
        try testing.expect(b > a);
        try testing.expect(b - a <= WINDOW_FRAMES * FRAME);
        try testing.expect(b - a >= EARLIEST_CUT_FRAMES * FRAME);
    }
    try testing.expect(total - starts[starts.len - 1] <= WINDOW_FRAMES * FRAME);
}

test "muted stretches do not hide the pauses of quiet speech" {
    // Half the recording is digital silence; speech sits at 0.01.
    const rms = try testing.allocator.alloc(f32, 80 * 50);
    defer testing.allocator.free(rms);
    @memset(rms[0 .. 40 * 50], 0.01);
    @memset(rms[40 * 50 ..], 0);
    @memset(rms[27 * 50 .. 27 * 50 + 20], 0.0005);
    const level = try speechLevel(testing.allocator, rms);
    try testing.expectEqual(@as(usize, 27 * 50 + 10), cutFrame(rms, 0, level));
}

test "frame loudness is the root mean square of 20 ms" {
    var samples: [2 * FRAME + 7]f32 = undefined;
    @memset(samples[0..FRAME], 0.5);
    @memset(samples[FRAME..], -0.25);
    var out: [4]f32 = undefined;
    try testing.expectEqual(@as(usize, 2), frameRms(&samples, &out));
    try testing.expectApproxEqAbs(@as(f32, 0.5), out[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.25), out[1], 1e-6);
}
