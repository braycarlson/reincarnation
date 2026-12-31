const std = @import("std");

const checksums = @import("checksums.zig");

const assert = std.debug.assert;

pub const Campaign = struct {
    events_max: u32,
    seed: u64,
};

const Shape = enum {
    lines,
    mutated,
    noise,
};

const line_count_max: u32 = 8;
const query: checksums.Query = .{ .name = "demo", .suffix = "-x86_64-linux.tar.gz" };
const text_bytes_max: u32 = 4096;

const names = [_][]const u8{
    "demo-v1.2.3-x86_64-linux.tar.gz",
    "demo-v1.2-x86_64-linux.tar.gz",
    "demo-v1.2.3-rc.1-x86_64-linux.tar.gz",
    "demo-extra-v1.0.0-x86_64-linux.tar.gz",
    "demo-v2.0.0-x86_64-windows.zip",
    "demo-v-x86_64-linux.tar.gz",
};

const separators = [_][]const u8{ "  ", " *", " ", "\t" };

comptime {
    assert(line_count_max * 128 < text_bytes_max);
    assert(names.len > 0);
}

pub fn run(campaign: *const Campaign) void {
    assert(campaign.events_max > 0);

    var prng = std.Random.DefaultPrng.init(campaign.seed);
    const random = prng.random();

    var text: [text_bytes_max]u8 = undefined;

    for (0..campaign.events_max) |_| {
        const length = text_build(random, &text);

        event(text[0..length]);
    }
}

fn event(text: []const u8) void {
    assert(text.len <= text_bytes_max);

    const asset = checksums.find(text, &query) catch |err| switch (err) {
        error.AssetAmbiguous, error.AssetMissing, error.ChecksumsInvalid => return,
    };

    assert(std.mem.startsWith(u8, asset.name, query.name ++ "-v"));
    assert(std.mem.endsWith(u8, asset.name, query.suffix));
    assert(asset.version.pre == null);
    assert(asset.version.build == null);

    const start = @intFromPtr(asset.name.ptr) - @intFromPtr(text.ptr);

    assert(start >= 66);
    assert(start + asset.name.len <= text.len);
}

fn text_build(random: std.Random, text: *[text_bytes_max]u8) u32 {
    assert(text.len == text_bytes_max);

    const length = switch (random.enumValue(Shape)) {
        .lines => lines_build(random, text),
        .mutated => mutated_build(random, text),
        .noise => noise_build(random, text),
    };

    assert(length <= text.len);

    return length;
}

fn lines_build(random: std.Random, text: *[text_bytes_max]u8) u32 {
    assert(text.len == text_bytes_max);

    var length: u32 = 0;
    const count = random.uintAtMost(u32, line_count_max);

    for (0..count) |_| {
        var digest: [checksums.digest_length]u8 = undefined;

        random.bytes(&digest);

        const hex = std.fmt.bytesToHex(digest, .lower);
        const separator = separators[random.uintLessThan(u32, separators.len)];
        const name = names[random.uintLessThan(u32, names.len)];
        const arguments = .{ &hex, separator, name };
        const line = std.mem.print(text[length..], "{s}{s}{s}\n", arguments) catch return length;

        assert(line[line.len - 1] == '\n');

        length += @intCast(line.len);
    }

    assert(length <= text.len);

    return length;
}

fn mutated_build(random: std.Random, text: *[text_bytes_max]u8) u32 {
    assert(text.len == text_bytes_max);

    const length = lines_build(random, text);

    if (length == 0) return length;

    const mutation_count = random.uintAtMost(u32, 4);

    for (0..mutation_count) |_| {
        text[random.uintLessThan(u32, length)] = random.int(u8);
    }

    return length;
}

fn noise_build(random: std.Random, text: *[text_bytes_max]u8) u32 {
    assert(text.len == text_bytes_max);

    const length = random.uintAtMost(u32, 512);

    random.bytes(text[0..length]);

    return length;
}

test run {
    run(&.{ .events_max = 2048, .seed = 0x5eed });
}
