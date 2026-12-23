// Decode ordinary PCM/IEEE-float RIFF WAVs to the Rust file owner's canonical
// 16 kHz mono PCM16 input. Stream both files, including audio longer than RAM.
const std = @import("std");
const Io = std.Io;
const rate_out = 16000;

const Format = struct {
    channels: u16,
    rate: u32,
    bits: u16,
    float: bool,
    stride: u16,

    fn parse(b: []const u8) !Format {
        if (b.len < 16) return error.InvalidWaveFormat;
        var tag = std.mem.readInt(u16, b[0..2], .little);
        if (tag == 0xfffe) {
            const tail = [_]u8{ 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xaa, 0, 0x38, 0x9b, 0x71 };
            if (b.len < 40 or std.mem.readInt(u16, b[16..18], .little) < 22 or !std.mem.eql(u8, b[26..40], &tail)) return error.InvalidWaveFormat;
            tag = std.mem.readInt(u16, b[24..26], .little);
        }
        const channels = std.mem.readInt(u16, b[2..4], .little);
        const rate = std.mem.readInt(u32, b[4..8], .little);
        const bits = std.mem.readInt(u16, b[14..16], .little);
        const stride = std.mem.readInt(u16, b[12..14], .little);
        if (channels == 0 or channels > 32 or rate < 1000 or rate > 384000) return error.InvalidWaveFormat;
        if (!((tag == 1 and (bits == 8 or bits == 16 or bits == 24 or bits == 32)) or (tag == 3 and (bits == 32 or bits == 64)))) return error.UnsupportedWaveEncoding;
        if (stride != channels * (bits / 8)) return error.InvalidWaveFormat;
        return .{ .channels = channels, .rate = rate, .bits = bits, .float = tag == 3, .stride = stride };
    }

    fn mono(self: Format, frame: []const u8) !f64 {
        const width: usize = self.bits / 8;
        var sum: f64 = 0;
        for (0..self.channels) |ch| {
            const b = frame[ch * width ..];
            const v: f64 = if (self.float) switch (self.bits) {
                32 => @as(f32, @bitCast(std.mem.readInt(u32, b[0..4], .little))),
                64 => @bitCast(std.mem.readInt(u64, b[0..8], .little)),
                else => unreachable,
            } else switch (self.bits) {
                8 => (@as(f64, @floatFromInt(b[0])) - 128) / 128,
                16 => @as(f64, @floatFromInt(std.mem.readInt(i16, b[0..2], .little))) / 32768,
                24 => @as(f64, @floatFromInt(std.mem.readInt(i24, b[0..3], .little))) / 8388608,
                32 => @as(f64, @floatFromInt(std.mem.readInt(i32, b[0..4], .little))) / 2147483648,
                else => unreachable,
            };
            if (!std.math.isFinite(v)) return error.InvalidSample;
            sum += v;
        }
        return std.math.clamp(sum / @as(f64, @floatFromInt(self.channels)), -1, 1);
    }
};

fn convert(io: Io, input: Io.File, output: Io.File) !void {
    const size = try input.length(io);
    var in_buffer: [4096]u8 = undefined;
    var source = input.reader(io, &in_buffer);
    const reader = &source.interface;
    var riff: [12]u8 = undefined;
    try reader.readSliceAll(&riff);
    if (!std.mem.eql(u8, riff[0..4], "RIFF") or !std.mem.eql(u8, riff[8..12], "WAVE")) return error.ExpectedWave;
    const limit = @as(u64, std.mem.readInt(u32, riff[4..8], .little)) + 8;
    if (limit > size) return error.TruncatedWave;
    var fmt: ?Format = null;
    var data_start: u64 = 0;
    var data_len: u32 = 0;
    var pos: u64 = 12;
    while (pos + 8 <= limit) {
        try source.seekTo(pos);
        var h: [8]u8 = undefined;
        try reader.readSliceAll(&h);
        const len = std.mem.readInt(u32, h[4..8], .little);
        pos += 8;
        if (pos + len > limit) return error.TruncatedWave;
        if (std.mem.eql(u8, h[0..4], "fmt ")) {
            var b: [40]u8 = undefined;
            const n = @min(len, b.len);
            try reader.readSliceAll(b[0..n]);
            fmt = try Format.parse(b[0..n]);
        } else if (std.mem.eql(u8, h[0..4], "data") and data_start == 0) {
            data_start = pos;
            data_len = len;
        }
        if (fmt != null and data_start != 0) break;
        pos += @as(u64, len) + (len % 2);
    }
    const f = fmt orelse return error.MissingFormat;
    if (data_len == 0 or data_len % f.stride != 0) return error.InvalidAudioData;
    const frames = @as(u64, data_len) / f.stride;
    const out_frames = (frames * rate_out + f.rate - 1) / f.rate;
    if (out_frames > (std.math.maxInt(u32) - 36) / 2) return error.WaveTooLong;
    const bytes: u32 = @intCast(out_frames * 2);
    var out_buffer: [4096]u8 = undefined;
    var sink = output.writer(io, &out_buffer);
    const out = &sink.interface;
    try out.writeAll("RIFF");
    try out.writeInt(u32, bytes + 36, .little);
    try out.writeAll("WAVEfmt ");
    try out.writeInt(u32, 16, .little);
    try out.writeInt(u16, 1, .little);
    try out.writeInt(u16, 1, .little);
    try out.writeInt(u32, rate_out, .little);
    try out.writeInt(u32, rate_out * 2, .little);
    try out.writeInt(u16, 2, .little);
    try out.writeInt(u16, 16, .little);
    try out.writeAll("data");
    try out.writeInt(u32, bytes, .little);
    try source.seekTo(data_start);
    if (f.rate == rate_out and f.channels == 1 and f.bits == 16 and !f.float) {
        var buffer: [16384]u8 = undefined;
        var left: usize = data_len;
        while (left > 0) {
            const n = @min(left, buffer.len);
            try reader.readSliceAll(buffer[0..n]);
            try out.writeAll(buffer[0..n]);
            left -= n;
        }
    } else {
        // Integrate source samples across each output interval. Integer phase
        // avoids drift across long meetings and handles the final partial frame.
        var frame: [32 * 8]u8 = undefined;
        var filled: u32 = 0;
        var integral: f64 = 0;
        for (0..@intCast(frames)) |_| {
            try reader.readSliceAll(frame[0..f.stride]);
            const value = try f.mono(frame[0..f.stride]);
            var left: u32 = rate_out;
            while (left > 0) {
                const step = @min(left, f.rate - filled);
                integral += value * @as(f64, @floatFromInt(step));
                filled += step;
                left -= step;
                if (filled == f.rate) {
                    try writeSample(out, integral / @as(f64, @floatFromInt(filled)));
                    filled = 0;
                    integral = 0;
                }
            }
        }
        if (filled > 0) try writeSample(out, integral / @as(f64, @floatFromInt(filled)));
    }
    try out.flush();
}

fn writeSample(out: *Io.Writer, value: f64) !void {
    try out.writeInt(i16, @intFromFloat(std.math.clamp(@round(value * 32768), -32768, 32767)), .little);
}

pub fn prepare(io: Io, a: std.mem.Allocator, source: []const u8, dir: []const u8) !void {
    const input = try Io.Dir.cwd().openFile(io, source, .{});
    defer input.close(io);
    const path = try Io.Dir.path.join(a, &.{ dir, "decoded.wav" });
    defer a.free(path);
    const output = try Io.Dir.cwd().createFile(io, path, .{ .exclusive = true });
    defer output.close(io);
    try convert(io, input, output);
    var stdout = Io.File.stdout().writerStreaming(io, &.{});
    try std.json.Stringify.value(.{ .status = "ok", .path = path }, .{}, &stdout.interface);
}

test "invalid channels and bit depth never overflow the block alignment check" {
    var fmt: [16]u8 = @splat(0);
    std.mem.writeInt(u16, fmt[0..2], 1, .little);
    std.mem.writeInt(u16, fmt[2..4], 32, .little);
    std.mem.writeInt(u32, fmt[4..8], 44100, .little);
    std.mem.writeInt(u16, fmt[14..16], 65535, .little);
    try std.testing.expectError(error.UnsupportedWaveEncoding, Format.parse(&fmt));
}

test "24-bit stereo PCM mixes signed samples before resampling" {
    const fmt = Format{ .channels = 2, .rate = 44100, .bits = 24, .float = false, .stride = 6 };
    try std.testing.expectEqual(@as(f64, -0.25), try fmt.mono(&.{ 0, 0, 0x80, 0, 0, 0x40 }));
}
