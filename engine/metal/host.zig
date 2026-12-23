// Process services from `main`: I/O, environment, clock and standard streams.
// Initialize once, before starting any thread. The environment is read-only.
const std = @import("std");

pub var process: std.process.Init = undefined;
var stdin_buffer: [4096]u8 = undefined;
var input: std.Io.File.Reader = undefined;

pub fn initialize(init: std.process.Init) void {
    process = init;
    input = std.Io.File.stdin().readerStreaming(init.io, &stdin_buffer);
}

pub fn getenv(name: []const u8) ?[]const u8 {
    return process.environ_map.get(name);
}

/// Unbuffered: every print reaches the parent process before the next step.
pub fn stdoutWriter() std.Io.File.Writer {
    return std.Io.File.stdout().writerStreaming(process.io, &.{});
}

/// The next line without its delimiter, or null at the end of the input.
pub fn readLine(buffer: []u8) !?[]u8 {
    var w = std.Io.Writer.fixed(buffer);
    const r = &input.interface;
    const n = try r.streamDelimiterLimit(&w, '\n', .limited(buffer.len));
    _ = r.takeByte() catch |err| switch (err) {
        error.EndOfStream => if (n == 0) return null,
        else => return err,
    };
    return w.buffered();
}

pub fn openFile(path: []const u8) !std.Io.File {
    return std.Io.Dir.cwd().openFile(process.io, path, .{});
}

pub fn createFile(path: []const u8) !std.Io.File {
    return std.Io.Dir.cwd().createFile(process.io, path, .{});
}

/// Reads a whole file into one allocation of exactly its size, so a long
/// recording never needs a second, larger buffer while it loads.
pub fn readFile(comptime T: type, allocator: std.mem.Allocator, path: []const u8, limit: usize) ![]align(@alignOf(T)) u8 {
    const file = try openFile(path);
    defer file.close(process.io);
    const size = try file.length(process.io);
    if (size > limit) return error.FileTooBig;
    const bytes = try allocator.alignedAlloc(u8, .of(T), @intCast(size));
    errdefer allocator.free(bytes);
    if (try file.readPositionalAll(process.io, bytes, 0) != bytes.len) return error.UnexpectedEndOfFile;
    return bytes;
}

pub const Timer = struct {
    origin: std.Io.Timestamp,

    pub fn start() Timer {
        return .{ .origin = std.Io.Clock.awake.now(process.io) };
    }

    /// Nanoseconds since `start`, `reset` or the last `lap`.
    pub fn read(self: Timer) u64 {
        return @intCast(self.origin.durationTo(std.Io.Clock.awake.now(process.io)).nanoseconds);
    }

    pub fn reset(self: *Timer) void {
        self.* = start();
    }

    /// Nanoseconds since the last lap, which starts the next one.
    pub fn lap(self: *Timer) u64 {
        const now = std.Io.Clock.awake.now(process.io);
        defer self.origin = now;
        return @intCast(self.origin.durationTo(now).nanoseconds);
    }
};
