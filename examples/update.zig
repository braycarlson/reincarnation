const std = @import("std");

const reincarnation = @import("reincarnation");

const assert = std.debug.assert;

const settings: reincarnation.Settings = .{
    .key = "98d6f1aedd8c245063acbe6402c1789ff2eaf0df98290be8c2b79db80bb56b4d",
    .name = "update",
    .releases = "https://github.com/owner/update/releases",
    .version = "0.1.0",
};

pub fn main(init: std.process.Init) !u8 {
    assert(init.minimal.args.vector.len > 0);

    const arguments = try init.minimal.args.toSlice(init.arena.allocator());

    assert(arguments.len > 0);

    if (arguments.len == 2) {
        if (std.mem.eql(u8, arguments[1], reincarnation.probe_argument)) {
            try std.Io.File.stdout().writeStreamingAll(init.io, settings.version ++ "\n");

            return 0;
        }
    }

    const program = try init.arena.allocator().create(reincarnation.Program);

    try program.init(init.io, &settings, .{ .executable = null, .transport = .{} });

    const outcome = program.update() catch |err| {
        const diagnostic = &program.diagnostic;

        std.debug.print("{t}: {s} answered {d}\n", .{
            err,
            diagnostic.url.slice(),
            diagnostic.status,
        });

        return 1;
    };

    const version = switch (outcome) {
        .current => return 0,
        .installed => |installed| installed,
    };

    std.debug.print("installed {d}.{d}.{d}\n", .{ version.major, version.minor, version.patch });

    return program.relaunch(&.{});
}
