const std = @import("std");

const bounded = @import("bounded");

const checksums = @import("checksums.zig");
const platform = @import("platform.zig");
const settings = @import("settings.zig");

const assert = std.debug.assert;

pub const Release = struct {
    releases: []const u8,
    tag: []const u8,
};

pub const Tag = struct {
    text: TagText,
    version: std.SemanticVersion,
};

pub const AssetName = bounded.BufferType(asset_bytes_max);
pub const EntryName = bounded.BufferType(entry_bytes_max);
pub const TagText = bounded.BufferType(tag_bytes_max);
pub const URL = bounded.BufferType(url_bytes_max);

pub const asset_bytes_max: u32 = 256;
pub const entry_bytes_max: u32 = asset_bytes_max * 2;
pub const tag_bytes_max: u32 = checksums.version_bytes_max + 1;
pub const url_bytes_max: u32 = settings.releases_bytes_max + 512;

const download_directory = "/download";
const join_parts_max: u32 = 8;
const latest_directory = "/latest/download/";
const tag_marker = 'v';

comptime {
    assert(url_bytes_max > settings.releases_bytes_max + latest_directory.len + asset_bytes_max);
    assert(entry_bytes_max > asset_bytes_max + settings.name_bytes_max);
}

pub fn url_latest(url: *URL, releases: []const u8) void {
    assert(releases.len > 0);
    assert(releases.len <= settings.releases_bytes_max);

    join(URL, url, &.{ releases, latest_directory, checksums.file_name });

    assert(url.count() > releases.len);
}

pub fn url_release(url: *URL, release: *const Release, file: []const u8) void {
    assert(release.releases.len <= settings.releases_bytes_max);
    assert(release.tag.len <= tag_bytes_max);
    assert(file.len <= asset_bytes_max);

    join(URL, url, &.{ release.releases, download_directory, "/", release.tag, "/", file });

    const parts_length = release.releases.len + release.tag.len + file.len;

    assert(url.count() == parts_length + download_directory.len + 2);
}

pub fn tag_parse(location: []const u8, tag: *Tag) bool {
    assert(checksums.file_name.len > 0);
    assert(tag_bytes_max > 1);

    const suffix = "/" ++ checksums.file_name;

    if (!std.mem.endsWith(u8, location, suffix)) return false;

    const head = location[0 .. location.len - suffix.len];
    const slash = std.mem.findScalarLast(u8, head, '/') orelse return false;
    const text = head[slash + 1 ..];

    if (!std.mem.endsWith(u8, head[0..slash], download_directory)) return false;
    if (text.len < 2) return false;
    if (text.len > tag_bytes_max) return false;
    if (text[0] != tag_marker) return false;

    const version = checksums.release_version_parse(text[1..]) orelse return false;

    join(TagText, &tag.text, &.{text});
    tag.version = version;

    return true;
}

pub fn asset_suffix(suffix: *AssetName, target: *const platform.Target) void {
    assert(target.platform.len > 0);
    assert(target.platform.len < @divFloor(asset_bytes_max, 2));

    join(AssetName, suffix, &.{ "-", target.platform, target.format.extension() });

    assert(suffix.count() > target.platform.len);
}

pub fn entry_name(
    entry: *EntryName,
    names: *const struct { asset: []const u8, program: []const u8 },
    target: *const platform.Target,
) void {
    assert(names.asset.len <= asset_bytes_max);
    assert(names.program.len <= settings.name_bytes_max);

    const extension = target.format.extension();

    assert(std.mem.endsWith(u8, names.asset, extension));

    const stem = names.asset[0 .. names.asset.len - extension.len];

    join(EntryName, entry, &.{ stem, "/", names.program, target.suffix });

    assert(entry.count() > names.program.len);
}

fn join(comptime Buffer: type, buffer: *Buffer, parts: []const []const u8) void {
    assert(parts.len > 0);
    assert(parts.len <= join_parts_max);

    buffer.* = .empty;

    for (parts) |part| {
        buffer.push(part) catch |err| switch (err) {
            error.Overflow => unreachable,
        };
    }
}

const testing = std.testing;

const linux: platform.Target = .{
    .format = .tar_gzip,
    .platform = "x86_64-linux",
    .suffix = "",
};

const windows: platform.Target = .{
    .format = .zip,
    .platform = "x86_64-windows",
    .suffix = ".exe",
};

test url_release {
    var url: URL = .empty;

    url_latest(&url, "https://github.com/owner/demo/releases");

    try testing.expectEqualStrings(
        "https://github.com/owner/demo/releases/latest/download/SHA256SUMS",
        url.slice(),
    );

    const release: Release = .{
        .releases = "https://github.com/owner/demo/releases",
        .tag = "v1.2.3",
    };

    url_release(&url, &release, "SHA256SUMS.sig");

    try testing.expectEqualStrings(
        "https://github.com/owner/demo/releases/download/v1.2.3/SHA256SUMS.sig",
        url.slice(),
    );
}

test tag_parse {
    var tag: Tag = .{ .text = .empty, .version = .{ .major = 0, .minor = 0, .patch = 0 } };

    const location = "https://github.com/Owner/Demo/releases/download/v1.2.3/SHA256SUMS";

    try testing.expect(tag_parse(location, &tag));
    try testing.expectEqualStrings("v1.2.3", tag.text.slice());
    try testing.expectEqual(@as(usize, 3), tag.version.patch);

    try testing.expect(!tag_parse("https://host/releases/download/1.2.3/SHA256SUMS", &tag));
    try testing.expect(!tag_parse("https://host/releases/download/v1.2.3-rc.1/SHA256SUMS", &tag));
    try testing.expect(!tag_parse("https://host/releases/latest/v1.2.3/SHA256SUMS", &tag));
    try testing.expect(!tag_parse("https://host/releases/download/v1.2.3/SHA256SUMS.sig", &tag));
    try testing.expect(!tag_parse("https://host/releases/download/v/SHA256SUMS", &tag));
}

test entry_name {
    var suffix: AssetName = .empty;
    var entry: EntryName = .empty;

    asset_suffix(&suffix, &linux);

    try testing.expectEqualStrings("-x86_64-linux.tar.gz", suffix.slice());

    entry_name(&entry, &.{ .asset = "demo-v1.2.3-x86_64-linux.tar.gz", .program = "demo" }, &linux);

    try testing.expectEqualStrings("demo-v1.2.3-x86_64-linux/demo", entry.slice());

    asset_suffix(&suffix, &windows);

    entry_name(
        &entry,
        &.{ .asset = "demo-v1.2.3-x86_64-windows.zip", .program = "demo" },
        &windows,
    );

    try testing.expectEqualStrings("-x86_64-windows.zip", suffix.slice());
    try testing.expectEqualStrings("demo-v1.2.3-x86_64-windows/demo.exe", entry.slice());
}
