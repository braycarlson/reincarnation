const std = @import("std");

const platform = @import("../platform.zig");

const assert = std.debug.assert;

const deleted_suffix = " (deleted)";

pub fn executable_resolve(
    io: std.Io,
    explicit: ?[]const u8,
    buffer: []u8,
) platform.ResolveError![]const u8 {
    assert(buffer.len > deleted_suffix.len);
    if (explicit) |path| assert(path.len > 0);

    const length = if (explicit) |path|
        std.Io.Dir.cwd().realPathFile(io, path, buffer) catch return error.ExecutableUnavailable
    else
        std.process.executablePath(io, buffer) catch return error.ExecutableUnavailable;

    const path = buffer[0..length];

    if (std.mem.endsWith(u8, path, deleted_suffix)) return error.ExecutableReplaced;

    assert(std.Io.Dir.path.isAbsolute(path));

    return path;
}

pub fn install(io: std.Io, paths: *const platform.Install) platform.MoveError!void {
    assert(paths.staged.len > 0);
    assert(paths.executable.len > 0);

    const directory = std.Io.Dir.cwd();

    directory.rename(paths.staged, directory, paths.executable, io) catch |err| {
        return platform.move_error_of(err);
    };
}

pub fn relaunch(io: std.Io, argv: []const []const u8) platform.RelaunchError {
    assert(argv.len > 0);
    assert(argv[0].len > 0);

    const failure = std.process.replace(io, .{ .argv = argv });

    return switch (failure) {
        else => error.RelaunchFailed,
    };
}
