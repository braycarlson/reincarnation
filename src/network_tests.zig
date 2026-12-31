const std = @import("std");

const feed = @import("feed.zig");
const http = @import("http.zig");
const program_module = @import("program.zig");

const assert = std.debug.assert;
const testing = std.testing;

const SHA256 = std.crypto.hash.sha2.Sha256;

const asset_digest = "88d4531297118f595bf2fd60f6f566aec2e559393802d1f436c380f0cbbd2828";
const http_options: http.HTTP.Options = .{};
const release: feed.Release = .{ .releases = releases, .tag = "v1.0.0" };
const releases = "https://github.com/PeterL1n/RobustVideoMatting/releases";
const sha256_options: SHA256.Options = .{};

test "a GitHub latest redirect names the newest tag" {
    const transport = try testing.allocator.create(http.HTTP);
    defer testing.allocator.destroy(transport);

    transport.init(testing.io, &http_options);
    defer transport.deinit();

    var url: feed.URL = .empty;
    var empty: [0]u8 = .{};
    var sink: std.Io.Writer = .fixed(&empty);
    var response: http.Response = .empty;

    feed.url_latest(&url, releases);

    const request: http.Request = .{ .bytes_max = 1, .redirects = false, .url = url.slice() };

    try transport.fetch(&request, &sink, &response);
    try testing.expectEqual(@as(u16, 302), response.status);

    var tag: feed.Tag = undefined;

    try testing.expect(feed.tag_parse(response.location.slice(), &tag));
    try testing.expectEqualStrings("v1.0.0", tag.text.slice());
}

test "a release asset streams through the CDN redirect and matches its digest" {
    const transport = try testing.allocator.create(http.HTTP);
    defer testing.allocator.destroy(transport);

    var result: anyerror!void = error.Unset;

    const config: std.Thread.SpawnConfig = .{ .stack_size = program_module.update_stack_bytes };
    const thread = try std.Thread.spawn(config, asset_stream, .{ transport, &result });

    thread.join();

    try result;
}

fn asset_stream(transport: *http.HTTP, result: *anyerror!void) void {
    assert(program_module.update_stack_bytes > 0);
    assert(releases.len > 0);

    result.* = asset_stream_run(transport);
}

fn asset_stream_run(transport: *http.HTTP) !void {
    assert(asset_digest.len == 64);

    transport.init(testing.io, &http_options);
    defer transport.deinit();

    var url: feed.URL = .empty;
    var discard_buffer: [16 * 1024]u8 = undefined;
    var hash_buffer: [16 * 1024]u8 = undefined;
    var discarding: std.Io.Writer.Discarding = .init(&discard_buffer);
    var hashed = discarding.writer.hashed(SHA256.init(sha256_options), &hash_buffer);
    var response: http.Response = .empty;

    feed.url_release(&url, &release, "rvm_mobilenetv3_fp32.onnx");

    const request: http.Request = .{
        .bytes_max = 32 * 1024 * 1024,
        .redirects = true,
        .url = url.slice(),
    };

    try transport.fetch(&request, &hashed.writer, &response);
    try hashed.writer.flush();
    try testing.expectEqual(@as(u16, 200), response.status);

    const digest = std.fmt.bytesToHex(hashed.hasher.finalResult(), .lower);

    try testing.expectEqualStrings(asset_digest, &digest);
}

test "a missing release asset is reported with its status" {
    const transport = try testing.allocator.create(http.HTTP);
    defer testing.allocator.destroy(transport);

    transport.init(testing.io, &http_options);
    defer transport.deinit();

    var url: feed.URL = .empty;
    var buffer: [64]u8 = undefined;
    var sink: std.Io.Writer = .fixed(&buffer);
    var response: http.Response = .empty;

    feed.url_release(&url, &release, "SHA256SUMS");

    const request: http.Request = .{ .bytes_max = 64, .redirects = true, .url = url.slice() };

    try testing.expectError(error.StatusUnexpected, transport.fetch(&request, &sink, &response));
    try testing.expectEqual(@as(u16, 404), response.status);
}
