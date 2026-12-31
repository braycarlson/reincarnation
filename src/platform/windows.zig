const std = @import("std");

const platform = @import("../platform.zig");

const assert = std.debug.assert;
const windows = std.os.windows;

extern "kernel32" fn MoveFileExW(
    existing: [*:0]const u16,
    new: [*:0]const u16,
    flags: windows.DWORD,
) callconv(.winapi) c_int;

const long_prefix = "\\\\?\\";
const move_flags: windows.DWORD = move_replace_existing | move_write_through;
const move_replace_existing: windows.DWORD = 0x1;
const move_write_through: windows.DWORD = 0x8;
const path_bytes_max: u32 = 4096;
const wide_length_max: u32 = path_bytes_max + long_prefix.len;

const Move = struct {
    source: []const u8,
    target: []const u8,
};

const Wide = [wide_length_max:0]u16;

pub fn executable_resolve(
    io: std.Io,
    explicit: ?[]const u8,
    buffer: []u8,
) platform.ResolveError![]const u8 {
    assert(buffer.len > 0);
    if (explicit) |path| assert(path.len > 0);

    const length = if (explicit) |path|
        std.Io.Dir.cwd().realPathFile(io, path, buffer) catch return error.ExecutableUnavailable
    else
        std.process.executablePath(io, buffer) catch return error.ExecutableUnavailable;

    const path = buffer[0..length];

    if (path.len > path_bytes_max) return error.ExecutableUnavailable;

    assert(std.Io.Dir.path.isAbsolute(path));

    return path;
}

pub fn install(_: std.Io, paths: *const platform.Install) platform.MoveError!void {
    assert(paths.staged.len > 0);
    assert(paths.old.len > 0);

    const aside: Move = .{ .source = paths.executable, .target = paths.old };
    const replace: Move = .{ .source = paths.staged, .target = paths.executable };
    const restore: Move = .{ .source = paths.old, .target = paths.executable };

    try move(&aside);

    move(&replace) catch |err| {
        move(&restore) catch return error.FileSystemFailed;

        return err;
    };
}

pub fn relaunch(io: std.Io, argv: []const []const u8) platform.RelaunchError {
    assert(argv.len > 0);
    assert(argv[0].len > 0);

    _ = std.process.spawn(io, .{
        .argv = argv,
        .stderr = .inherit,
        .stdin = .inherit,
        .stdout = .inherit,
    }) catch return error.RelaunchFailed;

    std.process.exit(0);
}

fn move(paths: *const Move) platform.MoveError!void {
    assert(paths.source.len > 0);
    assert(paths.target.len > 0);

    var source_wide: Wide = undefined;
    var target_wide: Wide = undefined;

    const source_path = try wide_of(paths.source, &source_wide);
    const target_path = try wide_of(paths.target, &target_wide);

    if (MoveFileExW(source_path.ptr, target_path.ptr, move_flags) != 0) return;

    return switch (windows.GetLastError()) {
        .ACCESS_DENIED, .SHARING_VIOLATION => error.AccessDenied,
        .DISK_FULL, .HANDLE_DISK_FULL => error.NoSpaceLeft,
        else => error.FileSystemFailed,
    };
}

fn wide_of(path: []const u8, buffer: *Wide) platform.MoveError![:0]const u16 {
    assert(path.len > 0);
    assert(buffer.len == wide_length_max);

    if (path.len > path_bytes_max) return error.FileSystemFailed;

    var length: usize = 0;

    if (drive_absolute(path)) {
        for (long_prefix) |byte| {
            buffer[length] = byte;
            length += 1;
        }
    }

    const written = std.unicode.wtf8ToWtf16Le(buffer[length..wide_length_max], path) catch {
        return error.FileSystemFailed;
    };

    length += written;
    buffer[length] = 0;

    assert(length <= wide_length_max);

    return buffer[0..length :0];
}

fn drive_absolute(path: []const u8) bool {
    assert(path.len > 0);

    if (path.len < 3) return false;
    if (!std.ascii.isAlphabetic(path[0])) return false;

    return path[1] == ':' and path[2] == '\\';
}
