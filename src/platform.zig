const std = @import("std");
const builtin = @import("builtin");

const archive = @import("archive.zig");

const assert = std.debug.assert;

pub const Install = struct {
    executable: []const u8,
    old: []const u8,
    staged: []const u8,
};

pub const Target = struct {
    format: archive.Format,
    platform: []const u8,
    suffix: []const u8,
};

pub const MoveError = error{
    AccessDenied,
    FileSystemFailed,
    NoSpaceLeft,
};

pub const RelaunchError = error{RelaunchFailed};

pub const ResolveError = error{
    ExecutableReplaced,
    ExecutableUnavailable,
};

pub const InstallError = MoveError || RelaunchError || ResolveError;

pub const Native = switch (builtin.target.os.tag) {
    .linux => @import("platform/linux.zig"),
    .windows => @import("platform/windows.zig"),
    else => @compileError("reincarnation: unsupported target OS"),
};

pub const native: Target = .{
    .format = switch (builtin.target.os.tag) {
        .windows => .zip,
        else => .tar_gzip,
    },
    .platform = @tagName(builtin.target.cpu.arch) ++ "-" ++ @tagName(builtin.target.os.tag),
    .suffix = switch (builtin.target.os.tag) {
        .windows => ".exe",
        else => "",
    },
};

comptime {
    assert(native.platform.len > "-".len);
    assert(std.mem.findScalar(u8, native.platform, '/') == null);
}

pub fn move_error_of(err: anyerror) MoveError {
    assert(@errorName(err).len > 0);

    return switch (err) {
        error.AccessDenied, error.PermissionDenied, error.FileBusy => error.AccessDenied,
        error.NoSpaceLeft, error.DiskQuota => error.NoSpaceLeft,
        else => error.FileSystemFailed,
    };
}

const testing = std.testing;

test native {
    try testing.expect(std.mem.endsWith(u8, native.platform, @tagName(builtin.target.os.tag)));

    if (builtin.target.os.tag == .windows) {
        try testing.expectEqualStrings(".exe", native.suffix);
        try testing.expectEqual(archive.Format.zip, native.format);
    } else {
        try testing.expectEqualStrings("", native.suffix);
        try testing.expectEqual(archive.Format.tar_gzip, native.format);
    }
}

test move_error_of {
    try testing.expectEqual(error.AccessDenied, move_error_of(error.PermissionDenied));
    try testing.expectEqual(error.NoSpaceLeft, move_error_of(error.DiskQuota));
    try testing.expectEqual(error.FileSystemFailed, move_error_of(error.SymLinkLoop));
}
