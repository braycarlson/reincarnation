const std = @import("std");

const manifest = @import("manifest");
const reincarnation = @import("reincarnation");

const assert = std.debug.assert;

const Mode = enum {
    probe,
    relaunch,
    relaunched,
    sleep,
};

pub const marker_text = "relaunched";

const sleep_ms: i64 = 30 * 1000;

const settings: reincarnation.Settings = .{
    .key = "98d6f1aedd8c245063acbe6402c1789ff2eaf0df98290be8c2b79db80bb56b4d",
    .name = "helper",
    .releases = "https://github.com/owner/helper/releases",
    .version = manifest.helper_version,
};

comptime {
    assert(manifest.helper_version.len > 0);
    assert(sleep_ms > 0);
}

pub fn main(init: std.process.Init) !u8 {
    assert(init.minimal.args.vector.len > 0);

    const arguments = try init.minimal.args.toSlice(init.arena.allocator());

    assert(arguments.len > 0);

    if (arguments.len < 2) return 2;

    const mode = mode_of(arguments[1]) orelse return 2;

    switch (mode) {
        .probe => {
            try std.Io.File.stdout().writeStreamingAll(init.io, manifest.helper_version ++ "\n");

            return 0;
        },
        .relaunch => {
            if (arguments.len != 3) return 2;

            const program = try init.arena.allocator().create(reincarnation.Program);

            try program.init(init.io, &settings, .{ .executable = null, .transport = .{} });

            return program.relaunch(&.{ "relaunched", arguments[2] });
        },
        .relaunched => {
            if (arguments.len != 3) return 2;

            const marker: std.Io.Dir.WriteFileOptions = .{
                .data = marker_text,
                .sub_path = arguments[2],
            };

            try std.Io.Dir.cwd().writeFile(init.io, marker);

            return 0;
        },
        .sleep => {
            try std.Io.sleep(init.io, .fromMilliseconds(sleep_ms), .awake);

            return 0;
        },
    }
}

fn mode_of(argument: []const u8) ?Mode {
    assert(reincarnation.probe_argument.len > 0);

    if (argument.len == 0) return null;
    if (std.mem.eql(u8, argument, reincarnation.probe_argument)) return .probe;

    const mode = std.meta.stringToEnum(Mode, argument) orelse return null;

    if (mode == .probe) return null;

    assert(std.mem.eql(u8, @tagName(mode), argument));

    return mode;
}
