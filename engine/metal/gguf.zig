// gguf.zig — read-only view of a GGUF v3 file: tensor lookup by name.
// Metadata values are skipped; callers check the shapes they need.
const std = @import("std");

pub const Type = enum(u32) { f32 = 0, f16 = 1, q8_0 = 8, _ };

pub const Tensor = struct {
    type: Type,
    /// ggml order: ne[0] is the contiguous (innermost) dimension.
    ne: [4]u64,
    bytes: []const u8,

    pub fn count(self: Tensor) usize {
        return @intCast(self.ne[0] * self.ne[1] * self.ne[2] * self.ne[3]);
    }
};

pub const File = struct {
    tensors: std.StringHashMapUnmanaged(Tensor),

    /// `bytes` must outlive the returned view.
    pub fn parse(a: std.mem.Allocator, bytes: []const u8) !File {
        var r = Reader{ .b = bytes };
        if (!std.mem.eql(u8, try r.take(4), "GGUF")) return error.NotGguf;
        if (try r.int(u32) != 3) return error.UnsupportedGgufVersion;
        const n_tensors = try r.int(u64);
        const n_meta = try r.int(u64);
        var alignment: u64 = 32;
        for (0..std.math.cast(usize, n_meta) orelse return error.CorruptGguf) |_| {
            const key = try r.string();
            const kind = try r.int(u32);
            if (std.mem.eql(u8, key, "general.alignment") and kind == 4) {
                alignment = try r.int(u32);
                if (alignment == 0 or !std.math.isPowerOfTwo(alignment)) return error.CorruptGguf;
            } else try r.skipValue(kind, 0);
        }

        var out = File{ .tensors = .empty };
        errdefer out.deinit(a);
        const Pending = struct { name: []const u8, type: Type, ne: [4]u64, offset: u64 };
        // A tensor entry takes at least 24 bytes, which bounds the allocation.
        if (n_tensors > bytes.len / 24) return error.CorruptGguf;
        const pending = try a.alloc(Pending, @intCast(n_tensors));
        defer a.free(pending);
        for (pending) |*p| {
            p.name = try r.string();
            const n_dims = try r.int(u32);
            if (n_dims == 0 or n_dims > 4) return error.CorruptGguf;
            p.ne = .{ 1, 1, 1, 1 };
            for (p.ne[0..n_dims]) |*d| d.* = try r.int(u64);
            p.type = @enumFromInt(try r.int(u32));
            p.offset = try r.int(u64);
        }
        const base = std.mem.alignForward(u64, r.pos, alignment);
        for (pending) |p| {
            var n: u64 = 1;
            for (p.ne) |d| n = std.math.mul(u64, n, d) catch return error.CorruptGguf;
            const size: u64 = switch (p.type) {
                .f32 => std.math.mul(u64, n, 4) catch return error.CorruptGguf,
                .f16 => std.math.mul(u64, n, 2) catch return error.CorruptGguf,
                .q8_0 => blk: {
                    if (p.ne[0] % 32 != 0) return error.CorruptGguf;
                    break :blk std.math.mul(u64, n / 32, 34) catch return error.CorruptGguf;
                },
                else => return error.UnsupportedTensorType,
            };
            const start = std.math.add(u64, base, p.offset) catch return error.CorruptGguf;
            const end = std.math.add(u64, start, size) catch return error.CorruptGguf;
            if (end > bytes.len) return error.CorruptGguf;
            try out.tensors.put(a, p.name, .{
                .type = p.type,
                .ne = p.ne,
                .bytes = bytes[@intCast(start)..@intCast(end)],
            });
        }
        return out;
    }

    pub fn deinit(self: *File, a: std.mem.Allocator) void {
        self.tensors.deinit(a);
    }

    /// The tensor `name`, which must have exactly this type and shape.
    pub fn get(self: File, name: []const u8, t: Type, ne: []const u64) !Tensor {
        const found = self.tensors.get(name) orelse return error.TensorNotFound;
        if (found.type != t) return error.UnexpectedTensorType;
        for (found.ne, 0..) |d, i| {
            if (d != (if (i < ne.len) ne[i] else 1)) return error.UnexpectedTensorShape;
        }
        return found;
    }
};

const Reader = struct {
    b: []const u8,
    pos: usize = 0,

    fn take(self: *Reader, n: u64) ![]const u8 {
        if (n > self.b.len - self.pos) return error.CorruptGguf;
        defer self.pos += @intCast(n);
        return self.b[self.pos..][0..@intCast(n)];
    }
    fn int(self: *Reader, comptime T: type) !T {
        return std.mem.readInt(T, (try self.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }
    fn string(self: *Reader) ![]const u8 {
        return self.take(try self.int(u64));
    }
    fn skipValue(self: *Reader, kind: u32, depth: u32) !void {
        switch (kind) {
            0, 1, 7 => _ = try self.take(1),
            2, 3 => _ = try self.take(2),
            4, 5, 6 => _ = try self.take(4),
            10, 11, 12 => _ = try self.take(8),
            8 => _ = try self.string(),
            9 => {
                if (depth > 3) return error.CorruptGguf;
                const item = try self.int(u32);
                const n = try self.int(u64);
                if (n > self.b.len) return error.CorruptGguf;
                for (0..@intCast(n)) |_| try self.skipValue(item, depth + 1);
            },
            else => return error.CorruptGguf,
        }
    }
};

test "reads one tensor and rejects a truncated file" {
    const a = std.testing.allocator;
    var buf: [256]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try w.writeAll("GGUF");
    try w.writeInt(u32, 3, .little);
    try w.writeInt(u64, 1, .little); // tensors
    try w.writeInt(u64, 1, .little); // metadata
    try w.writeInt(u64, 1, .little);
    try w.writeAll("k");
    try w.writeInt(u32, 9, .little); // array of two u8
    try w.writeInt(u32, 0, .little);
    try w.writeInt(u64, 2, .little);
    try w.writeAll("\x01\x02");
    try w.writeInt(u64, 1, .little);
    try w.writeAll("t");
    try w.writeInt(u32, 2, .little);
    try w.writeInt(u64, 2, .little);
    try w.writeInt(u64, 1, .little);
    try w.writeInt(u32, 0, .little); // f32
    try w.writeInt(u64, 0, .little);
    while (w.end % 32 != 0) try w.writeByte(0);
    try w.writeInt(u32, @bitCast(@as(f32, 1.5)), .little);
    try w.writeInt(u32, @bitCast(@as(f32, -2.0)), .little);

    var f = try File.parse(a, w.buffered());
    defer f.deinit(a);
    const t = try f.get("t", .f32, &.{2});
    try std.testing.expectEqual(@as(f32, -2.0), @as(f32, @bitCast(std.mem.readInt(u32, t.bytes[4..8], .little))));
    try std.testing.expectError(error.UnexpectedTensorShape, f.get("t", .f32, &.{3}));
    try std.testing.expectError(error.TensorNotFound, f.get("u", .f32, &.{2}));
    for (0..w.end) |n| try std.testing.expectError(error.CorruptGguf, parseShort(a, w.buffered()[0..n]));
}

fn parseShort(a: std.mem.Allocator, b: []const u8) !void {
    var f = try File.parse(a, b);
    f.deinit(a);
}
