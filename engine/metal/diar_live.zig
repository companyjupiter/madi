// diar_live.zig — Nemotron 3 Diarization as the live speaker backend
// (DIAR_BACKEND=nemotron). Joins preview and committed windows into one
// continuous stream and writes the engine's existing rows:
//   SPK   <t> <id> <dur> <margin>   who holds the floor
//   SPKOV <t> <id> <dur>            a second speaker at the same time
// Speaker ids are the model's slots (0–7). They do not change during a session,
// so no SPKFIX row is ever needed.
const std = @import("std");
const nemo = @import("diar_nemotron.zig");
const labels = @import("diar_labels.zig");

const RATE = 16000;
const MAX_FAILURES = 3;
/// The app gives a word outside every row to the row with the nearest start, so
/// long rows would lose the words right after them.
const MAX_ROW = 150;

pub const Live = struct {
    a: std.mem.Allocator,
    stream: nemo.Stream,
    labels: labels.Labels = .{},
    rows: std.ArrayList(labels.Row) = .empty,
    /// Global time of the first sample; null until audio arrives.
    origin: ?f64 = null,
    fed: usize = 0,
    failures: usize = 0,
    /// Set when audio after a flush began a new session: ids start over.
    restarted: bool = false,
    /// OSD=0 asks for one speaker at a time: no SPKOV rows.
    show_overlap: bool = true,

    pub fn init(a: std.mem.Allocator, model: *nemo.Model, geo: nemo.state.Geometry) !Live {
        return .{ .a = a, .stream = try nemo.Stream.init(a, model, geo) };
    }

    pub fn deinit(self: *Live) void {
        self.stream.deinit();
        self.labels.deinit(self.a);
        self.rows.deinit(self.a);
    }

    /// Hears a window that starts at `offset` seconds and prints new rows.
    /// Audio already heard is skipped, so windows may overlap. Labels are an
    /// extra: an error here never stops the transcription, only the labels
    /// once it keeps coming back.
    pub fn feed(self: *Live, out: *std.Io.Writer, offset: f64, pcm: []const f32) !void {
        if (pcm.len == 0 or self.failures >= MAX_FAILURES) return;
        self.hear(out, offset, pcm) catch |e| return self.failed(e);
        self.failures = 0;
    }

    fn failed(self: *Live, e: anyerror) !void {
        if (e == error.WriteFailed) return error.WriteFailed;
        self.failures += 1;
        std.debug.print("[diar] {s}{s}\n", .{ @errorName(e), if (self.failures >= MAX_FAILURES) " — no more speaker labels" else "" });
    }

    fn hear(self: *Live, out: *std.Io.Writer, offset: f64, pcm: []const f32) !void {
        if (self.stream.finished) { // FLUSH ended the session: start a new one
            const fresh = try Live.init(self.a, self.stream.m, self.stream.geo);
            const show_overlap = self.show_overlap;
            self.deinit();
            self.* = fresh;
            self.show_overlap = show_overlap;
            self.restarted = true;
        }
        const origin = self.origin orelse offset;
        self.origin = origin;
        const start: usize = @intFromFloat(@round(@max(0, offset - origin) * RATE));
        const how = labels.splice(self.fed, start, pcm.len);
        const quiet: [RATE / 10]f32 = @splat(0);
        var left = how.silence;
        while (left > 0) {
            const n = @min(left, quiet.len);
            self.fed += n; // the stream keeps the samples even if a step fails
            try self.stream.push(quiet[0..n]);
            left -= n;
        }
        self.fed += pcm.len - how.skip;
        try self.stream.push(pcm[how.skip..]);
        try self.emit(out);
    }

    /// Ends the session: prints the rows still waiting for look-ahead.
    pub fn flush(self: *Live, out: *std.Io.Writer) !void {
        if (self.failures >= MAX_FAILURES) return;
        self.end(out) catch |e| return self.failed(e);
    }

    fn end(self: *Live, out: *std.Io.Writer) !void {
        try self.stream.finish();
        try self.emit(out);
    }

    /// The speaker who is alone in the window at `offset`, for voiceprints.
    pub fn solo(self: Live, offset: f64, seconds: f64) ?u8 {
        const t = offset - (self.origin orelse return null);
        if (t < 0) return null;
        return self.labels.solo(@intFromFloat(@round(t * 100)), @intFromFloat(@round((t + seconds) * 100)));
    }

    fn emit(self: *Live, out: *std.Io.Writer) !void {
        self.rows.clearRetainingCapacity();
        try self.labels.push(self.a, self.stream.probs.items, &self.rows);
        self.stream.probs.clearRetainingCapacity();
        for (self.rows.items) |r| {
            if (r.overlap) {
                if (!self.show_overlap) continue;
                try out.print("SPKOV {d:.2} {d} {d:.2}\n", .{ self.at(r.f0), r.spk, toSeconds(r.f1 - r.f0) });
                continue;
            }
            var f0 = r.f0;
            while (f0 < r.f1) {
                const f1 = @min(r.f1, f0 + MAX_ROW);
                try out.print("SPK {d:.2} {d} {d:.2} {d:.2}\n", .{ self.at(f0), r.spk, toSeconds(f1 - f0), r.margin });
                f0 = f1;
            }
        }
    }

    fn at(self: Live, frame: usize) f64 {
        return self.origin.? + toSeconds(frame);
    }
    fn toSeconds(frames: usize) f64 {
        return @as(f64, @floatFromInt(frames)) / 100;
    }
};
