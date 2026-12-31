const std = @import("std");

const assert = std.debug.assert;

const Ed25519 = std.crypto.sign.Ed25519;

pub const Settings = struct {
    key: []const u8,
    name: []const u8,
    releases: []const u8,
    version: []const u8,
};

pub const SettingsError = error{
    KeyInvalid,
    NameInvalid,
    ReleasesInvalid,
    VersionInvalid,
};

pub const key_hex_length: u32 = Ed25519.PublicKey.encoded_length * 2;
pub const name_bytes_max: u32 = 64;
pub const releases_bytes_max: u32 = 512;
pub const version_bytes_max: u32 = 64;

const loopback_prefixes = [_][]const u8{ "http://127.0.0.1", "http://localhost" };
const secure_prefix = "https://";

comptime {
    assert(key_hex_length == 64);
    assert(releases_bytes_max > secure_prefix.len);
    assert(secure_prefix[secure_prefix.len - 1] == '/');

    for (loopback_prefixes) |prefix| assert(std.mem.startsWith(u8, prefix, "http://"));
}

pub fn key_parse(text: []const u8) SettingsError!Ed25519.PublicKey {
    assert(key_hex_length == 64);

    if (text.len != key_hex_length) return error.KeyInvalid;

    var bytes: [Ed25519.PublicKey.encoded_length]u8 = undefined;
    const decoded = std.fmt.hexToBytes(&bytes, text) catch return error.KeyInvalid;

    assert(decoded.len == bytes.len);

    return Ed25519.PublicKey.fromBytes(bytes) catch error.KeyInvalid;
}

pub fn name_check(name: []const u8) SettingsError!void {
    assert(name_bytes_max > 0);

    if (name.len == 0) return error.NameInvalid;
    if (name.len > name_bytes_max) return error.NameInvalid;
    if (!std.ascii.isAlphanumeric(name[0])) return error.NameInvalid;

    for (name) |byte| {
        if (!name_byte_valid(byte)) return error.NameInvalid;
    }
}

pub fn releases_check(releases: []const u8) SettingsError!void {
    assert(releases_bytes_max > 0);

    if (releases.len == 0) return error.ReleasesInvalid;
    if (releases.len > releases_bytes_max) return error.ReleasesInvalid;
    if (releases[releases.len - 1] == '/') return error.ReleasesInvalid;

    for (releases) |byte| {
        if (byte <= ' ') return error.ReleasesInvalid;
        if (byte >= 0x7f) return error.ReleasesInvalid;
    }

    _ = std.Uri.parse(releases) catch return error.ReleasesInvalid;

    if (host_follows(releases)) return;
    if (loopback_follows(releases)) return;

    return error.ReleasesInvalid;
}

pub fn version_parse(text: []const u8) SettingsError!std.SemanticVersion {
    assert(version_bytes_max > 0);

    if (text.len == 0) return error.VersionInvalid;
    if (text.len > version_bytes_max) return error.VersionInvalid;

    return std.SemanticVersion.parse(text) catch error.VersionInvalid;
}

fn name_byte_valid(byte: u8) bool {
    assert(name_bytes_max > 0);

    if (std.ascii.isAlphanumeric(byte)) return true;

    return byte == '-' or byte == '_' or byte == '.';
}

fn host_follows(releases: []const u8) bool {
    assert(releases.len > 0);

    if (!std.mem.startsWith(u8, releases, secure_prefix)) return false;

    const rest = releases[secure_prefix.len..];

    if (rest.len == 0) return false;

    return rest[0] != '/';
}

fn loopback_follows(releases: []const u8) bool {
    assert(releases.len > 0);

    for (loopback_prefixes) |prefix| {
        if (!std.mem.startsWith(u8, releases, prefix)) continue;

        const rest = releases[prefix.len..];

        if (rest.len == 0) return true;
        if (rest[0] == ':') return true;
        if (rest[0] == '/') return true;
    }

    return false;
}

const testing = std.testing;

const key_valid = "98d6f1aedd8c245063acbe6402c1789ff2eaf0df98290be8c2b79db80bb56b4d";

test Settings {
    const settings: Settings = .{
        .key = key_valid,
        .name = "demo",
        .releases = "https://github.com/owner/demo/releases",
        .version = "1.0.0",
    };

    _ = try key_parse(settings.key);

    try name_check(settings.name);
    try releases_check(settings.releases);

    const version = try version_parse(settings.version);

    try testing.expectEqual(@as(usize, 1), version.major);
}

test "a malformed key, name, feed, or version is refused" {
    const key_short = key_valid[0..62];
    const key_odd = "z" ++ key_valid[1..];

    try testing.expectError(error.KeyInvalid, key_parse(key_short));
    try testing.expectError(error.KeyInvalid, key_parse(key_odd));
    try testing.expectError(error.NameInvalid, name_check(""));
    try testing.expectError(error.NameInvalid, name_check(".hidden"));
    try testing.expectError(error.NameInvalid, name_check("a/b"));
    try testing.expectError(error.VersionInvalid, version_parse("1.0"));
    try testing.expectError(error.VersionInvalid, version_parse(""));
}

test releases_check {
    try releases_check("https://github.com/owner/demo/releases");
    try releases_check("http://127.0.0.1:8080/releases");
    try releases_check("http://localhost/releases");

    try testing.expectError(error.ReleasesInvalid, releases_check("http://example.com/releases"));
    try testing.expectError(error.ReleasesInvalid, releases_check("http://localhost.example"));
    try testing.expectError(error.ReleasesInvalid, releases_check("https:///releases"));
    try testing.expectError(error.ReleasesInvalid, releases_check("https://host/releases/"));
    try testing.expectError(error.ReleasesInvalid, releases_check("https://host/a b"));
    try testing.expectError(error.ReleasesInvalid, releases_check("ftp://host/releases"));
}
