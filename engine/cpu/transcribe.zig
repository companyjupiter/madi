// Windows file sidecar. The Rust supervisor owns input WAV normalization and
// cancellation. Keep working memory bounded to a single 30-second audio window.
const std = @import("std");
const mel = whisper.mel;
const whisper = @import("whisper");
const host = whisper.host;
const a = std.heap.page_allocator;
const Tensor = struct { offset: u64, bytes: usize, half: bool };
var tensors = std.StringHashMap(Tensor).init(a);
var model: std.Io.File = undefined;

extern fn madi_test_shader() bool;
extern fn madi_graphics_report() void;
extern fn madi_cpu_init(path: [*:0]const u16) bool;
extern fn madi_cpu_decode(features: [*]const f32, context: c_int, language: *u32, suppress: [*]const u32, n: usize, ids: [*]u32, confidence: [*]f32, planes: [*]f32, encoder_ms: *f32) c_int;

export fn madi_tensor_bytes(key: [*:0]const u8, half: bool) u64 {
    const tensor = tensors.get(std.mem.span(key)) orelse return 0;
    return if (tensor.half == half) tensor.bytes else 0;
}

export fn madi_read_tensor(key: [*:0]const u8, dest: [*]u8, size: usize) bool {
    const tensor = tensors.get(std.mem.span(key)) orelse return false;
    if (size != tensor.bytes) return false;
    return (model.readPositionalAll(host.process.io, dest[0..size], tensor.offset) catch return false) == size;
}

fn loadModel(path: []const u8, scratch: std.mem.Allocator) !void {
    model = try host.openFile(path);
    errdefer model.close(host.process.io);
    var buffer: [4096]u8 = undefined;
    var source = model.reader(host.process.io, &buffer);
    const reader = &source.interface;
    // Weight dimensions in the native graph are for this one shipped model.
    // Validate the same open handle used for all subsequent position reads.
    var sha = std.crypto.hash.sha2.Sha256.init(.{});
    var block: [128 * 1024]u8 = undefined;
    while (true) {
        const n = try reader.readSliceShort(&block);
        if (n == 0) break;
        sha.update(block[0..n]);
    }
    const digest = std.fmt.bytesToHex(sha.finalResult(), .lower);
    if (!std.mem.eql(u8, &digest, "1014fd3ad4450a2e43e473eebbab485b165fd68cbe932372071d86c522bb5c8e")) return error.UnexpectedWhisperModel;
    try source.seekTo(0);
    const len = try reader.takeInt(u64, .little);
    const header = try scratch.alloc(u8, @intCast(len));
    try reader.readSliceAll(header);
    const parsed = try std.json.parseFromSlice(std.json.Value, scratch, header, .{});
    var entries = parsed.value.object.iterator();
    while (entries.next()) |entry| {
        if (std.mem.eql(u8, entry.key_ptr.*, "__metadata__")) continue;
        const values = entry.value_ptr.object;
        const offsets = values.get("data_offsets").?.array.items;
        const start: u64 = @intCast(offsets[0].integer);
        const end: u64 = @intCast(offsets[1].integer);
        try tensors.put(entry.key_ptr.*, .{ .offset = 8 + len + start, .bytes = @intCast(end - start), .half = std.mem.eql(u8, values.get("dtype").?.string, "F16") });
    }
}

fn readAsset(comptime T: type, dir: []const u8, name: []const u8, count: usize) ![]T {
    const path = try std.Io.Dir.path.join(a, &.{ dir, name });
    defer a.free(path);
    const result = try a.alloc(T, count);
    const file = try host.openFile(path);
    defer file.close(host.process.io);
    if (try file.length(host.process.io) != count * @sizeOf(T)) return error.InvalidAsset;
    const bytes = std.mem.sliceAsBytes(result);
    if (try file.readPositionalAll(host.process.io, bytes, 0) != bytes.len) return error.InvalidAsset;
    return result;
}

pub fn main(init: std.process.Init) !void {
    host.initialize(init);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 2 and std.mem.eql(u8, args[1], "--test-software-shader")) {
        if (!madi_test_shader()) return error.ShaderSelfTestFailed;
        return;
    }
    if (args.len == 3) return @import("wav.zig").prepare(init.io, a, args[1], args[2]);
    if (args.len != 4) return error.ExpectedModelWavAndBpe;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try loadModel(args[1], arena.allocator());
    defer model.close(init.io);
    defer tensors.deinit();
    const engine_dir = try std.process.executableDirPathAlloc(init.io, a);
    const dll = try std.Io.Dir.path.join(a, &.{ engine_dir, "madi-openblas.dll" });
    if (!madi_cpu_init(try std.unicode.wtf8ToWtf16LeAllocZ(a, dll))) return error.CpuBackendUnavailable;
    defer madi_graphics_report();

    const assets = std.Io.Dir.path.dirname(args[3]) orelse ".";
    const filters = try readAsset(f32, assets, "mel_filters.bin", mel.N_MELS * mel.MEL_FILTER_STRIDE);
    const suppress = try readAsset(u32, assets, "suppress_tokens.bin", 88);
    const file = try host.openFile(args[2]);
    defer file.close(init.io);
    var file_buffer: [4096]u8 = undefined;
    var source = file.reader(init.io, &file_buffer);
    var header: [44]u8 = undefined;
    try source.interface.readSliceAll(&header);
    if (!std.mem.eql(u8, header[0..4], "RIFF") or !std.mem.eql(u8, header[8..16], "WAVEfmt ") or
        !std.mem.eql(u8, header[36..40], "data") or std.mem.readInt(u16, header[20..22], .little) != 1 or
        std.mem.readInt(u16, header[22..24], .little) != 1 or std.mem.readInt(u32, header[24..28], .little) != 16000 or
        std.mem.readInt(u16, header[34..36], .little) != 16) return error.ExpectedNormalizedWav;
    const bytes = std.mem.readInt(u32, header[40..44], .little);
    if (bytes % 2 != 0 or try file.length(init.io) != 44 + @as(u64, bytes)) return error.TruncatedWav;
    const total = bytes / 2;
    const pcm = try a.alloc(i16, mel.CHUNK_SAMPLES);
    const samples = try a.alloc(f32, mel.CHUNK_SAMPLES);
    const features = try a.alloc(f32, mel.N_MELS * mel.N_FRAMES);
    const energy = try a.alloc(f32, mel.CHUNK_SAMPLES / 16);
    const planes = try a.alloc(f32, 6 * 448 * 1500);
    var ids: [448]u32 = undefined;
    var confidence: [448]f32 = undefined;
    const events: ?std.Io.File = if (host.getenv("EVENTS_FILE")) |p| try host.createFile(p) else null;
    whisper.useEventFile(events);
    defer if (events) |ev| ev.close(init.io);
    const locked: u32 = if (host.getenv("WHISPER_LANG_ID")) |value| try std.fmt.parseInt(u32, value, 10) else 0;
    if (locked != 0 and (locked < 50259 or locked >= 50359)) return error.UnknownLanguage;
    var stdout = host.stdoutWriter();
    const out = &stdout.interface;
    whisper.evMeta("large-v3-turbo-q8", locked, 16000);
    try out.print("[8] audio: {d} samples → {d} chunks\n", .{ total, std.math.divCeil(u32, total, mel.CHUNK_SAMPLES) catch unreachable });
    var offset: u32 = 0;
    var index: u32 = 0;
    while (offset < total) : (index += 1) {
        const n = @min(total - offset, mel.CHUNK_SAMPLES);
        try source.interface.readSliceAll(std.mem.sliceAsBytes(pcm[0..n]));
        @memset(samples, 0);
        var peak: f32 = 0;
        for (pcm[0..n], samples[0..n]) |v, *s| {
            s.* = @as(f32, @floatFromInt(v)) / 32768.0;
            peak = @max(peak, @abs(s.*));
        }
        try out.print("[perf] chunk {d}\n", .{index + 1});
        if (peak > 0.0001 and n >= 320) {
            mel.melSpectrogram(samples, filters, features);
            var lang = locked;
            const frames = (n + 319) / 320;
            const context = if (peak < 0.1) 1500 else @min(1500, @max(576, (frames + 224 + 63) / 64 * 64));
            @memset(planes, 0);
            @memset(&confidence, 1);
            var timer = host.Timer.start();
            var enc_ms: f32 = 0;
            const count = madi_cpu_decode(features.ptr, @intCast(context), &lang, suppress.ptr, suppress.len, &ids, &confidence, planes.ptr, &enc_ms);
            if (count < 0) return error.CpuDecodeFailed;
            const dec_ms = @max(@as(f32, @floatFromInt(timer.read())) / std.time.ns_per_ms - enc_ms, 0.001);
            try out.print("[lang] detected token {d}\n", .{lang});
            const num_tokens: usize = @intCast(count);
            const text = try whisper.decodeTokens(a, args[3], ids[4..][0..num_tokens]);
            defer a.free(text);
            var log_sum: f32 = 0;
            for (confidence[4..][0..num_tokens]) |c| log_sum += @log(@max(c, 1e-30));
            const first = @as(f32, @floatFromInt(offset)) / 16000.0;
            const last = @as(f32, @floatFromInt(offset + n)) / 16000.0;
            const nt: f32 = @floatFromInt(num_tokens);
            whisper.evSeg(index, first, last, text, nt * 1000 / dec_ms, enc_ms, dec_ms, 1, false, log_sum / @max(nt, 1), "none", lang, 0);
            const num = whisper.energyEnvelope(samples[0..n], energy);
            try whisper.wordTimestamps(out, args[3], planes.ptr, &ids, @intCast(count), 4, @as(f32, @floatFromInt(offset)) / 16000.0, n, energy[0..num], &confidence, false);
        }
        offset += n;
    }
}
