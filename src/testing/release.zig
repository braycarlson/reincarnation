const std = @import("std");

const checksums_module = @import("../checksums.zig");
const FakeTransport = @import("fake_transport.zig");
const feed = @import("../feed.zig");
const platform = @import("../platform.zig");

const assert = std.debug.assert;

const Allocator = std.mem.Allocator;
const CRC32 = std.hash.Crc32;
const Ed25519 = std.crypto.sign.Ed25519;
const SHA256 = std.crypto.hash.sha2.Sha256;

const Release = @This();

archive: []u8,
asset: feed.AssetName,
checksums: []u8,
key: [settings_key_length]u8,
signature: [Ed25519.Signature.encoded_length]u8,
tag: feed.TagText,
urls: [route_count]feed.URL,
routes: [route_count]FakeTransport.Route,

pub const Options = struct {
    name: []const u8,
    program: []const u8,
    releases: []const u8,
    version: []const u8,
};

const Header = struct {
    crc: u32,
    name_length: u16,
    size: u32,
};

pub const route_count: u32 = 4;

const deflate_stored_bytes_max: u32 = 65535;
const seed: [Ed25519.KeyPair.seed_length]u8 = @splat(7);
const settings_key_length: u32 = Ed25519.PublicKey.encoded_length * 2;
const sha256_options: SHA256.Options = .{};

comptime {
    assert(route_count == 4);
    assert(settings_key_length == 64);
}

pub fn init(release: *Release, allocator: Allocator, options: *const Options) !void {
    assert(options.name.len > 0);
    assert(options.program.len > 0);

    const key_pair = try Ed25519.KeyPair.generateDeterministic(seed);

    release.key = std.fmt.bytesToHex(key_pair.public_key.toBytes(), .lower);
    release.tag = .empty;
    release.asset = .empty;

    try release.tag.print("v{s}", .{options.version});
    try release.asset.print("{s}-v{s}-{s}{s}", .{
        options.name,
        options.version,
        platform.native.platform,
        platform.native.format.extension(),
    });

    release.archive = try archive_build(allocator, release.asset.slice(), options);
    errdefer allocator.free(release.archive);

    release.checksums = try release.checksums_build(allocator);
    errdefer allocator.free(release.checksums);

    const signature = try key_pair.sign(release.checksums, null);

    release.signature = signature.toBytes();
    release.routes_build(options.releases);

    assert(release.routes[0].status == 302);
}

pub fn deinit(release: *Release, allocator: Allocator) void {
    assert(release.archive.len > 0);
    assert(release.checksums.len > 0);

    allocator.free(release.archive);
    allocator.free(release.checksums);
}

fn routes_build(release: *Release, releases: []const u8) void {
    assert(releases.len > 0);
    assert(release.tag.count() > 1);

    const published: feed.Release = .{ .releases = releases, .tag = release.tag.slice() };

    feed.url_latest(&release.urls[0], releases);
    feed.url_release(&release.urls[1], &published, checksums_module.file_name);
    feed.url_release(&release.urls[2], &published, checksums_module.signature_file_name);
    feed.url_release(&release.urls[3], &published, release.asset.slice());

    release.routes = .{
        .{ .location = release.urls[1].slice(), .status = 302, .url = release.urls[0].slice() },
        .{ .body = release.checksums, .url = release.urls[1].slice() },
        .{ .body = &release.signature, .url = release.urls[2].slice() },
        .{ .body = release.archive, .url = release.urls[3].slice() },
    };
}

fn checksums_build(release: *const Release, allocator: Allocator) ![]u8 {
    assert(release.archive.len > 0);
    assert(release.asset.count() > 0);

    var digest: [SHA256.digest_length]u8 = undefined;

    SHA256.hash(release.archive, &digest, sha256_options);

    const hex = std.fmt.bytesToHex(digest, .lower);

    return allocator.print("{s}  {s}\n", .{ &hex, release.asset.slice() });
}

fn archive_build(allocator: Allocator, asset: []const u8, options: *const Options) ![]u8 {
    assert(asset.len > 0);
    assert(options.program.len > 0);

    const extension = platform.native.format.extension();

    assert(std.mem.endsWith(u8, asset, extension));

    var entry: feed.EntryName = .empty;

    feed.entry_name(&entry, &.{ .asset = asset, .program = options.name }, &platform.native);

    return switch (platform.native.format) {
        .tar_gzip => tar_gzip_build(allocator, &entry, options.program),
        .zip => zip_build(allocator, &entry, options.program),
    };
}

fn tar_gzip_build(allocator: Allocator, entry: *const feed.EntryName, program: []const u8) ![]u8 {
    assert(entry.count() > 0);
    assert(program.len > 0);

    var tar_bytes: std.Io.Writer.Allocating = .init(allocator);
    defer tar_bytes.deinit();

    var tar: std.tar.Writer = .{ .underlying_writer = &tar_bytes.writer };

    try tar.writeFileBytes(entry.slice(), program, .{ .mode = 0o755 });
    try tar.finishPedantically();

    return gzip_stored(allocator, tar_bytes.written());
}

fn gzip_stored(allocator: Allocator, data: []const u8) ![]u8 {
    assert(data.len > 0);
    assert(data.len < std.math.maxInt(u32));

    var output: std.Io.Writer.Allocating = .init(allocator);
    errdefer output.deinit();

    const writer = &output.writer;
    const block_count = @divCeil(data.len, deflate_stored_bytes_max);

    try writer.writeAll(&.{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff });

    for (0..block_count) |index| {
        const start = index * deflate_stored_bytes_max;
        const end = @min(start + deflate_stored_bytes_max, data.len);
        const length: u16 = @intCast(end - start);
        const last = index + 1 == block_count;

        try writer.writeByte(@intFromBool(last));
        try writer.writeInt(u16, length, .little);
        try writer.writeInt(u16, ~length, .little);
        try writer.writeAll(data[start..end]);
    }

    try writer.writeInt(u32, CRC32.hash(data), .little);
    try writer.writeInt(u32, @intCast(data.len), .little);

    return output.toOwnedSlice();
}

fn zip_build(allocator: Allocator, entry: *const feed.EntryName, program: []const u8) ![]u8 {
    assert(entry.count() > 0);
    assert(entry.count() < std.math.maxInt(u16));
    assert(program.len > 0);
    assert(program.len <= std.math.maxInt(u32));

    var output: std.Io.Writer.Allocating = .init(allocator);
    errdefer output.deinit();

    const writer = &output.writer;

    const header: Header = .{
        .crc = CRC32.hash(program),
        .name_length = @intCast(entry.count()),
        .size = @intCast(program.len),
    };

    try zip_header(writer, .{ 0x50, 0x4b, 3, 4 }, &header);
    try writer.writeAll(entry.slice());
    try writer.writeAll(program);

    const directory_offset: u32 = @intCast(output.written().len);

    try writer.writeAll(&.{ 0x50, 0x4b, 1, 2, 20, 0 });
    try zip_header_tail(writer, &header);
    try writer.writeAll(&.{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 });
    try writer.writeAll(entry.slice());

    const directory_size: u32 = @as(u32, @intCast(output.written().len)) - directory_offset;

    try writer.writeAll(&.{ 0x50, 0x4b, 5, 6, 0, 0, 0, 0, 1, 0, 1, 0 });
    try writer.writeInt(u32, directory_size, .little);
    try writer.writeInt(u32, directory_offset, .little);
    try writer.writeInt(u16, 0, .little);

    return output.toOwnedSlice();
}

fn zip_header(writer: *std.Io.Writer, signature: [4]u8, header: *const Header) !void {
    assert(signature[0] == 0x50);
    assert(header.name_length > 0);

    try writer.writeAll(&signature);
    try zip_header_tail(writer, header);
    try writer.writeInt(u16, 0, .little);
}

fn zip_header_tail(writer: *std.Io.Writer, header: *const Header) !void {
    assert(header.name_length > 0);
    assert(header.size > 0);

    try writer.writeAll(&.{ 20, 0, 0, 0, 0, 0, 0, 0, 0x21, 0 });
    try writer.writeInt(u32, header.crc, .little);
    try writer.writeInt(u32, header.size, .little);
    try writer.writeInt(u32, header.size, .little);
    try writer.writeInt(u16, header.name_length, .little);
}

const testing = std.testing;

test Release {
    var release: Release = undefined;

    try release.init(testing.allocator, &.{
        .name = "demo",
        .program = "program bytes",
        .releases = "https://github.com/owner/demo/releases",
        .version = "1.1.0",
    });

    defer release.deinit(testing.allocator);

    var suffix: feed.AssetName = .empty;

    feed.asset_suffix(&suffix, &platform.native);

    const query: checksums_module.Query = .{ .name = "demo", .suffix = suffix.slice() };
    const asset = try checksums_module.find(release.checksums, &query);

    try testing.expectEqualStrings(release.asset.slice(), asset.name);
    try testing.expectEqualStrings("v1.1.0", release.tag.slice());

    const key = try Ed25519.PublicKey.fromBytes(try hex_decode(&release.key));
    const signature = Ed25519.Signature.fromBytes(release.signature);

    try signature.verify(release.checksums, key);
}

fn hex_decode(text: *const [settings_key_length]u8) ![Ed25519.PublicKey.encoded_length]u8 {
    var result: [Ed25519.PublicKey.encoded_length]u8 = undefined;

    _ = try std.fmt.hexToBytes(&result, text);

    return result;
}
