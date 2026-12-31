const std = @import("std");

const checksums_fuzz = @import("checksums_fuzz.zig");

const assert = std.debug.assert;

const Fuzzer = enum {
    checksums,
    smoke,
};

const events_max_default: u32 = 1_000_000;
const events_max_smoke: u32 = 4096;
const seed_smoke: u64 = 0x5eed;
const usage_text = "usage: fuzz <checksums|smoke> [seed]\n";

comptime {
    assert(events_max_smoke < events_max_default);
}

pub fn main(init: std.process.Init) !void {
    assert(init.minimal.args.vector.len < std.math.maxInt(u32));

    const arguments = try init.minimal.args.toSlice(init.arena.allocator());
    if (arguments.len < 2) return usage();
    if (arguments.len > 3) return usage();

    const fuzzer = std.meta.stringToEnum(Fuzzer, arguments[1]) orelse return usage();
    const seed_text = if (arguments.len == 3) arguments[2] else "";

    assert(std.mem.eql(u8, @tagName(fuzzer), arguments[1]));

    if (fuzzer == .smoke) {
        if (seed_text.len > 0) return usage();

        run(.checksums, &.{ .events_max = events_max_smoke, .seed = seed_smoke });

        return;
    }

    const seed = try seed_of(init.io, seed_text);

    run(fuzzer, &.{ .events_max = events_max_default, .seed = seed });
}

fn run(fuzzer: Fuzzer, campaign: *const checksums_fuzz.Campaign) void {
    assert(fuzzer != .smoke);
    assert(campaign.events_max > 0);
    assert(campaign.events_max <= events_max_default);

    std.debug.print("fuzz {t}: seed={d} events_max={d}\n", .{
        fuzzer,
        campaign.seed,
        campaign.events_max,
    });

    switch (fuzzer) {
        .checksums => checksums_fuzz.run(campaign),
        .smoke => unreachable,
    }
}

fn usage() error{ArgumentsInvalid} {
    assert(usage_text.len > 0);

    std.debug.print("{s}", .{usage_text});

    return error.ArgumentsInvalid;
}

fn seed_of(io: std.Io, text: []const u8) error{ArgumentsInvalid}!u64 {
    assert(text.len < std.math.maxInt(u32));

    if (text.len > 0) return std.fmt.parseInt(u64, text, 10) catch usage();

    var result: u64 = 0;

    io.random(std.mem.asBytes(&result));

    return result;
}
