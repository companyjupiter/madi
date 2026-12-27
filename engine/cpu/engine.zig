//! The whole Whisper engine (files, live meetings, speakers) without Metal.
//! Everything is `engine/metal/transcribe.zig`; this root picks the CPU backend
//! and, where there is one, offers the graphics chip to the encoder.
const std = @import("std");
const builtin = @import("builtin");
const whisper = @import("whisper");

pub const madi_cpu_backend = true;
const graphics = builtin.os.tag == .windows or @import("options").graphics_test;

pub fn main(init: std.process.Init) !void {
    if (graphics) {
        const args = try init.minimal.args.toSlice(init.arena.allocator());
        if (args.len == 2 and std.mem.eql(u8, args[1], "--test-graphics")) {
            whisper.host.initialize(init);
            return @import("graphics.zig").check();
        }
    }
    if (graphics) whisper.encoder.accelerator = @import("graphics.zig").accelerator;
    return whisper.main(init);
}
