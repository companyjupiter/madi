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

/// The 8-bit dot products of newer x86 processors (Intel since 2020, AMD since
/// 2022): acc + Σ unsigned · signed over four neighbouring bytes, eight lanes.
/// Written as instructions because the engines are built for plain AVX2.
pub const vnni = struct {
    pub const Kind = enum { none, vex, evex };
    const x86 = @import("builtin").cpu.arch == .x86_64;

    pub inline fn dot(comptime kind: Kind, acc: @Vector(8, i32), unsigned: @Vector(32, u8), signed: @Vector(32, i8)) @Vector(8, i32) {
        if (!x86 or kind == .none) return plain(acc, unsigned, signed);
        return asm ("{" ++ @tagName(kind) ++ "} vpdpbusd %[signed], %[unsigned], %[acc]"
            : [acc] "=x" (-> @Vector(8, i32)),
            : [_] "0" (acc),
              [unsigned] "x" (unsigned),
              [signed] "xm" (signed),
        );
    }
    fn plain(acc: [8]i32, unsigned: [32]u8, signed: [32]i8) [8]i32 {
        var out = acc;
        for (unsigned, signed, 0..) |u, s, i| out[i / 4] += @as(i32, u) * s;
        return out;
    }

    /// Asks the processor, then checks one answer against plain arithmetic.
    pub fn detect() Kind {
        if (!x86 or getenv("MADI_CPU_PLAIN") != null) return .none;
        if (cpuid(0, 0)[0] < 7) return .none;
        const features = cpuid(7, 0);
        const kind: Kind = if (features[0] >= 1 and cpuid(7, 1)[0] >> 4 & 1 == 1)
            .vex
        else if (features[1] >> 16 & 1 == 1 and features[1] >> 31 == 1 and features[2] >> 11 & 1 == 1 and savedState() & 0xe6 == 0xe6)
            .evex
        else
            .none;
        var u: [32]u8 = undefined;
        var s: [32]i8 = undefined;
        for (&u, &s, 0..) |*a, *b, i| {
            a.* = @truncate(i * 57 + 200);
            b.* = @bitCast(@as(u8, @truncate(i * 83 + 129)));
        }
        const start: @Vector(8, i32) = @splat(-12345);
        const same = switch (kind) {
            .none => true,
            inline else => |k| @reduce(.And, dot(k, start, u, s) == @as(@Vector(8, i32), plain(start, u, s))),
        };
        return if (same) kind else .none;
    }
    fn cpuid(leaf: u32, sub: u32) [4]u32 {
        if (!x86) return @splat(0);
        var a: u32 = undefined;
        var b: u32 = undefined;
        var c: u32 = undefined;
        var d: u32 = undefined;
        asm volatile ("cpuid"
            : [a] "={eax}" (a),
              [b] "={ebx}" (b),
              [c] "={ecx}" (c),
              [d] "={edx}" (d),
            : [leaf] "{eax}" (leaf),
              [sub] "{ecx}" (sub),
        );
        return .{ a, b, c, d };
    }
    /// The registers Windows or Linux keeps when it switches threads.
    fn savedState() u32 {
        if (!x86) return 0;
        return asm volatile ("xgetbv"
            : [a] "={eax}" (-> u32),
            : [c] "{ecx}" (@as(u32, 0)),
            : .{ .edx = true });
    }
};
