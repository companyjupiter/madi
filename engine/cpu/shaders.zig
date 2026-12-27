//! The bytecode that ships for `encoder.hlsl`. Windows' HLSL compiler can take
//! minutes for it, so a Windows CI runner compiles it once (`madi-engine.exe
//! --compile-shaders encoder.dxbc`). It fits every chip; the driver translates it.
const std = @import("std");

pub const source: [:0]const u8 = @embedFile("encoder.hlsl");
/// Each bytecode follows its identity (8 bytes) and its length (4 bytes, then 4 unused).
pub const shipped align(4) = @embedFile("encoder.dxbc").*;
/// Raise it when `madi_gfx_compile` makes something else of the same source.
const COMPILER = 2;

pub const Shape = struct { size: [4]u32, half: bool };
/// GR, GC, RB, CB of encoder.hlsl. A tile is GR * RB rows by GC * CB * 4
/// columns. Wide tiles read the input from memory half as often.
pub const shapes = [_]Shape{
    .{ .size = .{ 16, 8, 4, 2 }, .half = false },
    .{ .size = .{ 16, 16, 4, 1 }, .half = false },
    .{ .size = .{ 8, 8, 8, 2 }, .half = false },
    .{ .size = .{ 16, 8, 4, 2 }, .half = true },
    .{ .size = .{ 8, 8, 8, 2 }, .half = true },
    .{ .size = .{ 8, 16, 8, 2 }, .half = false },
    .{ .size = .{ 8, 16, 8, 2 }, .half = true },
    .{ .size = .{ 8, 8, 8, 4 }, .half = true },
};

pub const Shader = struct {
    entry: [:0]const u8,
    shape: Shape,

    /// Everything the bytecode is made from.
    pub fn identity(s: Shader) u64 {
        var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
        for ([_][]const u8{ &.{ COMPILER, @intFromBool(s.shape.half) }, std.mem.asBytes(&s.shape.size), s.entry, "\x00", source }) |part| hash.update(part);
        return std.mem.readInt(u64, hash.finalResult()[0..8], .little);
    }
    pub fn format(s: Shader, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{s} {any}{s}", .{ s.entry, s.shape.size, if (s.shape.half) " half" else "" });
    }
};
/// Every shader the engine can ask for.
pub const all = list: {
    var list: [3 + shapes.len]Shader = undefined;
    for ([_][:0]const u8{ "norm", "attention", "rope" }, list[0..3]) |entry, *to| to.* = .{ .entry = entry, .shape = shapes[0] };
    for (shapes, list[3..]) |shape, *to| to.* = .{ .entry = "gemm", .shape = shape };
    break :list list;
};

/// Null when `library` lacks it, is damaged before it, or was made from another source.
pub fn find(library: []align(4) const u8, identity: u64) ?[]align(4) const u8 {
    var at: usize = 0;
    while (at + 16 <= library.len) {
        const code = library[at + 16 ..];
        const bytes = std.mem.readInt(u32, library[at + 8 ..][0..4], .little);
        if (bytes % 4 != 0 or bytes > code.len) return null;
        if (std.mem.readInt(u64, library[at..][0..8], .little) == identity) return @alignCast(code[0..bytes]);
        at += 16 + bytes;
    }
    return null;
}
pub fn append(library: *std.ArrayList(u8), gpa: std.mem.Allocator, identity: u64, code: []const u8) !void {
    var head: [16]u8 = @splat(0);
    std.mem.writeInt(u64, head[0..8], identity, .little);
    std.mem.writeInt(u32, head[8..12], @intCast(code.len), .little);
    try library.appendSlice(gpa, &head);
    try library.appendSlice(gpa, code);
}

test "the shipped bytecode belongs to encoder.hlsl" {
    for (all) |shader| if (find(&shipped, shader.identity()) == null) {
        std.debug.print("encoder.dxbc has no {f} of this encoder.hlsl\n", .{shader});
        return error.StaleBytecode;
    };
}
test "missing, stale and damaged bytecode is never found" {
    const gpa = std.testing.allocator;
    var library: std.ArrayList(u8) = .empty;
    defer library.deinit(gpa);
    for (all[0..2], [_][]const u8{ "DXBC1234", "DXBC" }) |shader, code| try append(&library, gpa, shader.identity(), code);
    const aligned = try gpa.alignedAlloc(u8, .@"4", library.items.len);
    defer gpa.free(aligned);
    @memcpy(aligned, library.items);
    try std.testing.expectEqualStrings("DXBC1234", find(aligned, all[0].identity()).?);
    try std.testing.expectEqualStrings("DXBC", find(aligned, all[1].identity()).?);
    try std.testing.expectEqual(null, find(aligned, all[2].identity()));
    try std.testing.expectEqual(null, find(&.{}, all[0].identity()));
    try std.testing.expectEqual(null, find(aligned[0 .. aligned.len - 4], all[1].identity()));
    aligned[8] = 255; // the first length
    try std.testing.expectEqual(null, find(aligned, all[1].identity()));
}
