const std = @import("std");

const assert = std.debug.assert;

pub const Asset = struct {
    digest: [digest_length]u8,
    name: []const u8,
    version: std.SemanticVersion,
};

pub const Query = struct {
    name: []const u8,
    suffix: []const u8,
};

pub const ChecksumsError = error{
    AssetAmbiguous,
    AssetMissing,
    ChecksumsInvalid,
};

const Line = struct {
    digest: [digest_length]u8,
    name: []const u8,
};

pub const digest_length: u32 = 32;
pub const file_name = "SHA256SUMS";
pub const line_count_max: u32 = 2048;
pub const signature_file_name = "SHA256SUMS.sig";
pub const text_bytes_max: u32 = 64 * 1024;
pub const version_bytes_max: u32 = 32;

const digest_hex_length: u32 = digest_length * 2;
const name_forbidden = "/\\\r\t";
const version_marker = "-v";

comptime {
    assert(digest_hex_length == 64);
    assert(line_count_max > 0);
}

pub fn find(text: []const u8, query: *const Query) ChecksumsError!Asset {
    assert(text.len <= text_bytes_max);
    assert(query.name.len > 0);
    assert(query.suffix.len > 0);

    var lines = std.mem.splitScalar(u8, text, '\n');
    var result: ?Asset = null;

    for (0..line_count_max) |_| {
        const line = lines.next() orelse {
            if (result) |asset| return asset;

            return error.AssetMissing;
        };

        if (line.len == 0) continue;

        const entry = try line_parse(line);
        const version = version_of(entry.name, query) orelse continue;

        if (result != null) return error.AssetAmbiguous;

        result = .{ .digest = entry.digest, .name = entry.name, .version = version };
    }

    return error.ChecksumsInvalid;
}

pub fn release_version_parse(text: []const u8) ?std.SemanticVersion {
    assert(version_bytes_max > 0);

    if (text.len == 0) return null;
    if (text.len > version_bytes_max) return null;

    const version = std.SemanticVersion.parse(text) catch |err| switch (err) {
        error.InvalidVersion, error.Overflow => return null,
    };

    if (version.pre != null) return null;
    if (version.build != null) return null;

    return version;
}

fn line_parse(line: []const u8) ChecksumsError!Line {
    assert(line.len > 0);
    assert(std.mem.findScalar(u8, line, '\n') == null);

    if (line.len <= digest_hex_length + 2) return error.ChecksumsInvalid;

    const separator = line[digest_hex_length..][0..2];

    if (separator[0] != ' ') return error.ChecksumsInvalid;

    switch (separator[1]) {
        ' ', '*' => {},
        else => return error.ChecksumsInvalid,
    }

    var result: Line = .{ .digest = undefined, .name = line[digest_hex_length + 2 ..] };

    const hex = line[0..digest_hex_length];
    const decoded = std.fmt.hexToBytes(&result.digest, hex) catch return error.ChecksumsInvalid;

    assert(decoded.len == digest_length);

    if (std.mem.findAny(u8, result.name, name_forbidden) != null) return error.ChecksumsInvalid;

    return result;
}

fn version_of(name: []const u8, query: *const Query) ?std.SemanticVersion {
    assert(name.len > 0);
    assert(query.name.len > 0);

    if (!std.mem.startsWith(u8, name, query.name)) return null;

    const rest = name[query.name.len..];

    if (!std.mem.startsWith(u8, rest, version_marker)) return null;
    if (!std.mem.endsWith(u8, rest, query.suffix)) return null;
    if (rest.len <= version_marker.len + query.suffix.len) return null;

    const text = rest[version_marker.len .. rest.len - query.suffix.len];

    return release_version_parse(text);
}

const testing = std.testing;

const linux_query: Query = .{ .name = "demo", .suffix = "-x86_64-linux.tar.gz" };
const sha256_options: std.crypto.hash.sha2.Sha256.Options = .{};
const windows_query: Query = .{ .name = "demo", .suffix = "-x86_64-windows.zip" };

fn digest_of_file(path: []const u8) ![digest_length]u8 {
    assert(std.mem.startsWith(u8, path, "src/fixtures/"));

    const bytes = try std.Io.Dir.cwd().readFileAlloc(
        testing.io,
        path,
        testing.allocator,
        .limited(1024 * 1024),
    );

    defer testing.allocator.free(bytes);

    var result: [digest_length]u8 = undefined;

    std.crypto.hash.sha2.Sha256.hash(bytes, &result, sha256_options);

    return result;
}

test find {
    const text = try std.Io.Dir.cwd().readFileAlloc(
        testing.io,
        "src/fixtures/SHA256SUMS",
        testing.allocator,
        .limited(64 * 1024),
    );

    defer testing.allocator.free(text);

    const linux = try find(text, &linux_query);
    const windows = try find(text, &windows_query);

    try testing.expectEqualStrings("demo-v1.2.3-x86_64-linux.tar.gz", linux.name);
    try testing.expectEqualStrings("demo-v1.2.3-x86_64-windows.zip", windows.name);
    try testing.expectEqual(@as(usize, 1), linux.version.major);
    try testing.expectEqual(@as(usize, 2), linux.version.minor);
    try testing.expectEqual(@as(usize, 3), linux.version.patch);
    try testing.expectEqual(try digest_of_file("src/fixtures/demo.tar.gz"), linux.digest);
    try testing.expectEqual(try digest_of_file("src/fixtures/demo.zip"), windows.digest);
}

test "the binary separator is accepted and other programs are ignored" {
    const digest: [64]u8 = @splat('a');

    const text = digest ++ " *demo-v2.0.0-x86_64-linux.tar.gz\n" ++
        digest ++ "  demo-extra-v9.0.0-x86_64-linux.tar.gz\n" ++
        digest ++ "  demo-v3.0.0-x86_64-windows.zip\n";

    const asset = try find(text, &linux_query);

    try testing.expectEqual(@as(usize, 2), asset.version.major);
    try testing.expectEqual(@as(u8, 0xaa), asset.digest[31]);
}

test "a duplicate, a missing, a pre-release, and a malformed line are refused" {
    const digest: [64]u8 = @splat('b');
    const line = digest ++ "  demo-v1.0.0-x86_64-linux.tar.gz\n";
    const other = digest ++ "  demo-v1.0.1-x86_64-linux.tar.gz\n";
    const pre = digest ++ "  demo-v1.0.0-rc.1-x86_64-linux.tar.gz\n";
    const both = line ++ other;

    try testing.expectError(error.AssetAmbiguous, find(both, &linux_query));
    try testing.expectError(error.AssetMissing, find(line, &windows_query));
    try testing.expectError(error.AssetMissing, find(pre, &linux_query));
    try testing.expectError(error.AssetMissing, find("", &linux_query));

    const short = "abc  demo-v1.0.0-x86_64-linux.tar.gz\n";
    const odd = "z" ++ digest[1..] ++ "  demo-v1.0.0-x86_64-linux.tar.gz\n";
    const crlf = digest ++ "  demo-v1.0.0-x86_64-linux.tar.gz\r\n";

    try testing.expectError(error.ChecksumsInvalid, find(short, &linux_query));
    try testing.expectError(error.ChecksumsInvalid, find(odd, &linux_query));
    try testing.expectError(error.ChecksumsInvalid, find(crlf, &linux_query));
}

test release_version_parse {
    try testing.expect(release_version_parse("1.2.3") != null);
    try testing.expect(release_version_parse("1.2") == null);
    try testing.expect(release_version_parse("1.2.3-rc.1") == null);
    try testing.expect(release_version_parse("1.2.3+build") == null);
    try testing.expect(release_version_parse("") == null);
}
