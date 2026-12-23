const std = @import("std");
const host = @import("host.zig");

extern fn mtl_test_buffer_hash_delete_chain() c_int;

pub fn main(init: std.process.Init) !void {
    host.initialize(init);
    const rc = mtl_test_buffer_hash_delete_chain();
    if (rc != 0) return error.BufferHashDeleteChainBroken;
    var stdout = host.stdoutWriter();
    try stdout.interface.print("PASS buffer hash delete-chain\n", .{});
}
