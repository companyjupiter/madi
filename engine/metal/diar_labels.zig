// diar_labels.zig — turns growing speaker probabilities into label rows that
// are never taken back, plus the bookkeeping that keeps live audio contiguous.
// No GPU and no I/O.
//
// Segments only ever grow as frames arrive (padding, gap filling and the
// minimum length look at the past), so each call reports just the frames that
// became speech since the last one. Their union equals the offline segments.
const std = @import("std");
const st = @import("diar_nemotron_state.zig");

const Frame = [st.N_SPK]f32;
const NONE: u8 = 0xFF;

/// Speech of `spk` in [f0, f1) (10 ms frames). `overlap` = someone else holds
/// the floor there. `margin` = lead over the next speaker's probability.
pub const Row = struct { f0: usize, f1: usize, spk: u8, overlap: bool, margin: f32 };

pub const Labels = struct {
    cfg: st.Segmentation = .{},
    /// Probabilities from frame `base`; older ones can no longer change a row.
    probs: std.ArrayList(Frame) = .empty,
    base: usize = 0,
    /// Per frame since the start: reported speakers (bit set) and floor holder.
    spoken: std.ArrayList(u8) = .empty,
    floor: std.ArrayList(u8) = .empty,

    const TRIM_AT = 6000; // 60 s
    const KEEP = 1000;

    pub fn deinit(self: *Labels, a: std.mem.Allocator) void {
        self.probs.deinit(a);
        self.spoken.deinit(a);
        self.floor.deinit(a);
    }

    /// Adds frames and appends the new rows, ordered by start time.
    pub fn push(self: *Labels, a: std.mem.Allocator, frames: []const Frame, rows: *std.ArrayList(Row)) !void {
        if (frames.len == 0) return;
        try self.probs.appendSlice(a, frames);
        try self.spoken.appendNTimes(a, 0, frames.len);
        try self.floor.appendNTimes(a, NONE, frames.len);
        const n = self.probs.items.len;
        const spoken = self.spoken.items[self.base..];
        const floor = self.floor.items[self.base..];

        var segs = std.ArrayList(st.Segment).empty;
        defer segs.deinit(a);
        try st.segments(a, self.probs.items, self.cfg, &segs);
        const added = try a.alloc(u8, n);
        defer a.free(added);
        @memset(added, 0);
        for (segs.items) |g| {
            const bit = @as(u8, 1) << @intCast(g.spk);
            for (frameAt(g.t0)..@min(n, frameAt(g.t1))) |f| added[f] |= bit & ~spoken[f];
        }

        // Where nobody holds the floor yet, the likeliest new speaker of each
        // stretch with the same speakers takes it.
        var f: usize = 0;
        while (f < n) {
            const mask = added[f];
            var e = f + 1;
            if (mask != 0 and floor[f] == NONE) {
                while (e < n and added[e] == mask and floor[e] == NONE) e += 1;
                var best: u8 = @ctz(mask);
                for (0..st.N_SPK) |s| {
                    if (mask >> @intCast(s) & 1 != 0 and self.mean(f, e, s) > self.mean(f, e, best)) best = @intCast(s);
                }
                @memset(floor[f..e], best);
            }
            f = e;
        }

        const first = rows.items.len;
        for (0..st.N_SPK) |s| {
            const bit = @as(u8, 1) << @intCast(s);
            f = 0;
            while (f < n) {
                if (added[f] & bit == 0) {
                    f += 1;
                    continue;
                }
                const holds = floor[f] == s;
                var e = f + 1;
                while (e < n and added[e] & bit != 0 and (floor[e] == s) == holds) e += 1;
                var rival: f32 = 0;
                for (0..st.N_SPK) |r| {
                    if (r != s) rival = @max(rival, self.mean(f, e, r));
                }
                try rows.append(a, .{
                    .f0 = self.base + f,
                    .f1 = self.base + e,
                    .spk = @intCast(s),
                    .overlap = !holds,
                    .margin = @max(0, self.mean(f, e, s) - rival),
                });
                f = e;
            }
        }
        std.mem.sort(Row, rows.items[first..], {}, struct {
            fn less(_: void, x: Row, y: Row) bool {
                return x.f0 < y.f0;
            }
        }.less);
        for (spoken, added) |*m, x| m.* |= x;
        self.trim();
    }

    /// The only speaker reported in at least 80% of [f0, f1), if nobody else is.
    pub fn solo(self: Labels, f0: usize, f1: usize) ?u8 {
        const end = @min(f1, self.spoken.items.len);
        if (f0 >= end) return null;
        var all: u8 = 0;
        var speech: usize = 0;
        for (self.spoken.items[f0..end]) |m| {
            all |= m;
            if (m != 0) speech += 1;
        }
        if (@popCount(all) != 1 or speech * 5 < (f1 - f0) * 4) return null;
        return @ctz(all);
    }

    fn mean(self: Labels, f0: usize, f1: usize, s: usize) f32 {
        var sum: f32 = 0;
        for (self.probs.items[f0..f1]) |p| sum += p[s];
        return sum / @as(f32, @floatFromInt(f1 - f0));
    }

    /// Drops history before a silence too long for padding or gap filling to
    /// bridge: segments on both sides stay as they are.
    fn trim(self: *Labels) void {
        const n = self.probs.items.len;
        if (n <= TRIM_AT) return;
        const need = frameAt(self.cfg.min_off + self.cfg.pad_onset + self.cfg.pad_offset + 0.5);
        const quiet = @min(self.cfg.onset, self.cfg.offset);
        var run: usize = 0;
        var cut: usize = 0;
        for (self.probs.items[0 .. n - KEEP], 0..) |p, f| {
            run = if (std.mem.max(f32, &p) < quiet) run + 1 else 0;
            if (run >= need) cut = f - need / 2;
        }
        if (cut == 0) return;
        std.mem.copyForwards(Frame, self.probs.items[0 .. n - cut], self.probs.items[cut..]);
        self.probs.shrinkRetainingCapacity(n - cut);
        self.base += cut;
    }
};

fn frameAt(t: f64) usize {
    return @intFromFloat(@round(t / st.SEC_PER_FRAME));
}

/// Live windows overlap (previews re-send the open window) and may leave gaps.
pub const Splice = struct { silence: usize, skip: usize };

/// How to append a window starting at sample `start` to a stream that already
/// holds `fed` samples. Offsets arrive rounded to milliseconds.
pub fn splice(fed: usize, start: usize, len: usize) Splice {
    const slack = 160;
    if (start > fed + slack) return .{ .silence = start - fed, .skip = 0 };
    if (start + slack < fed) return .{ .silence = 0, .skip = @min(len, fed - start) };
    return .{ .silence = 0, .skip = 0 };
}

test "splice skips what was heard, fills gaps and ignores rounding" {
    try std.testing.expectEqual(Splice{ .silence = 0, .skip = 0 }, splice(16000, 16000, 100));
    try std.testing.expectEqual(Splice{ .silence = 0, .skip = 0 }, splice(16000, 15992, 100));
    try std.testing.expectEqual(Splice{ .silence = 0, .skip = 8000 }, splice(16000, 8000, 32000));
    try std.testing.expectEqual(Splice{ .silence = 0, .skip = 100 }, splice(16000, 8000, 100));
    try std.testing.expectEqual(Splice{ .silence = 16000, .skip = 0 }, splice(16000, 32000, 100));
}

test "rows reported piecemeal add up to the offline segments" {
    const a = std.testing.allocator;
    var rng = std.Random.DefaultPrng.init(7);
    const r = rng.random();
    // Three speakers with random turns, pauses and overlaps over 3 minutes.
    const probs = try a.alloc(Frame, 18000);
    defer a.free(probs);
    @memset(probs, @splat(0.02));
    for (0..3) |s| {
        var f: usize = r.uintLessThan(usize, 500);
        while (f < probs.len) {
            const end = @min(probs.len, f + 5 + r.uintLessThan(usize, 400));
            for (probs[f..end]) |*p| p[s] = 0.5 + 0.5 * r.float(f32);
            f = end + r.uintLessThan(usize, 900);
        }
    }
    var segs = std.ArrayList(st.Segment).empty;
    defer segs.deinit(a);
    try st.segments(a, probs, .{}, &segs);
    const want = try a.alloc(u8, probs.len);
    defer a.free(want);
    @memset(want, 0);
    for (segs.items) |g| for (want[frameAt(g.t0)..frameAt(g.t1)]) |*m| {
        m.* |= @as(u8, 1) << @intCast(g.spk);
    };

    var labels = Labels{};
    defer labels.deinit(a);
    var rows = std.ArrayList(Row).empty;
    defer rows.deinit(a);
    var f: usize = 0;
    while (f < probs.len) {
        const e = @min(probs.len, f + 72 + r.uintLessThan(usize, 200));
        try labels.push(a, probs[f..e], &rows);
        f = e;
    }
    try std.testing.expect(labels.base > 0); // history was trimmed on the way

    const got = try a.alloc(u8, probs.len);
    defer a.free(got);
    @memset(got, 0);
    const holders = try a.alloc(u8, probs.len);
    defer a.free(holders);
    @memset(holders, 0);
    for (rows.items) |row| for (row.f0..row.f1) |i| {
        const bit = @as(u8, 1) << @intCast(row.spk);
        try std.testing.expect(got[i] & bit == 0); // never repeated
        got[i] |= bit;
        if (!row.overlap) holders[i] += 1;
    };
    try std.testing.expectEqualSlices(u8, want, got);
    for (want, holders) |w, h| try std.testing.expectEqual(@as(u8, if (w != 0) 1 else 0), h);
}

test "solo needs one speaker for most of the window" {
    const a = std.testing.allocator;
    var labels = Labels{};
    defer labels.deinit(a);
    try labels.spoken.appendNTimes(a, 0b100, 130);
    try labels.spoken.appendNTimes(a, 0, 20);
    try labels.spoken.appendNTimes(a, 0b101, 150);
    try std.testing.expectEqual(@as(?u8, 2), labels.solo(0, 150));
    try std.testing.expectEqual(@as(?u8, null), labels.solo(50, 200));
    try std.testing.expectEqual(@as(?u8, null), labels.solo(150, 300));
    try std.testing.expectEqual(@as(?u8, null), labels.solo(300, 450));
}
