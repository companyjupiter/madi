// test_diar.zig — verify the Zig ResNet34 speaker embedding against the
// onnx-exact numpy reference on a single 1.5 s segment.
const std = @import("std");
const host = @import("host.zig");
const diar = @import("diar_resnet.zig");
const alloc = std.heap.page_allocator;

pub fn main(init: std.process.Init) !void {
    host.initialize(init);
    var stdout = host.stdoutWriter();
    const out = &stdout.interface;
    var m = try diar.Model.load(alloc, "/tmp/resnet34_weights.bin", "/tmp/kaldi_melbank.f32");
    const sig_bytes = try host.readFile(f32, alloc, "/tmp/seg.f32", 1 << 24);
    const sig = std.mem.bytesAsSlice(f32, sig_bytes);
    var t = host.Timer.start();
    const e = try diar.embed(&m, sig);
    const ms = @as(f64, @floatFromInt(t.read())) / 1e6;
    try out.print("embed[:6] = {d:.5} {d:.5} {d:.5} {d:.5} {d:.5} {d:.5}\n", .{ e[0], e[1], e[2], e[3], e[4], e[5] });
    try out.print("({d:.1} ms / 1.5s segment)\n", .{ms});
    var f = try host.createFile("/tmp/zig_emb.f32");
    defer f.close(host.process.io);
    try f.writeStreamingAll(host.process.io, std.mem.sliceAsBytes(e[0..]));
}
