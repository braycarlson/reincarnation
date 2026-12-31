const std = @import("std");

const http = @import("../http.zig");

const assert = std.debug.assert;

const FakeTransport = @This();

options: Options,

pub const Options = struct {
    recorder: ?*Recorder = null,
    routes: []const Route = &.{},
};

pub const Route = struct {
    body: []const u8 = "",
    fault: ?http.TransportError = null,
    location: []const u8 = "",
    status: u16 = 200,
    url: []const u8,
};

pub const Recorder = struct {
    count: u32,

    pub const empty: Recorder = .{ .count = 0 };
};

const hops_max: u32 = 3;
const routes_max: u32 = 64;

pub fn init(fake: *FakeTransport, _: std.Io, options: *const Options) void {
    assert(options.routes.len <= routes_max);

    fake.options = options.*;

    assert(fake.options.routes.len == options.routes.len);
}

pub fn deinit(fake: *FakeTransport) void {
    assert(fake.options.routes.len <= routes_max);

    fake.options = .{};
}

pub fn fetch(
    fake: *FakeTransport,
    request: *const http.Request,
    sink: *std.Io.Writer,
    response: *http.Response,
) http.FetchError!void {
    assert(request.url.len > 0);
    assert(request.bytes_max > 0);

    response.* = .empty;

    if (fake.options.recorder) |recorder| recorder.count += 1;

    var url = request.url;

    for (0..hops_max + 1) |_| {
        const route = fake.route_find(url) orelse {
            response.status = 404;

            if (!request.redirects) return;

            return error.StatusUnexpected;
        };

        if (route.fault) |fault| return fault;

        response.status = route.status;

        if (!request.redirects) {
            response.location.set(route.location) catch return error.ResponseInvalid;

            return;
        }

        if (@divFloor(route.status, 100) == 3) {
            url = route.location;

            continue;
        }

        if (route.status != 200) return error.StatusUnexpected;
        if (route.body.len > request.bytes_max) return error.ResponseTooLarge;

        sink.writeAll(route.body) catch return error.WriteFailed;

        return;
    }

    return error.ConnectionFailed;
}

fn route_find(fake: *const FakeTransport, url: []const u8) ?*const Route {
    assert(url.len > 0);
    assert(fake.options.routes.len <= routes_max);

    for (fake.options.routes) |*route| {
        if (std.mem.eql(u8, route.url, url)) return route;
    }

    return null;
}

const testing = std.testing;

test fetch {
    var recorder: Recorder = .empty;

    const routes = [_]Route{
        .{ .location = "https://host/b", .status = 302, .url = "https://host/a" },
        .{ .body = "hello", .url = "https://host/b" },
    };

    var fake: FakeTransport = undefined;

    fake.init(testing.io, &.{ .recorder = &recorder, .routes = &routes });
    defer fake.deinit();

    var buffer: [16]u8 = undefined;
    var sink: std.Io.Writer = .fixed(&buffer);
    var response: http.Response = .empty;

    const first = "https://host/a";
    const followed: http.Request = .{ .bytes_max = 16, .redirects = true, .url = first };
    const unfollowed: http.Request = .{ .bytes_max = 1, .redirects = false, .url = first };
    const absent: http.Request = .{ .bytes_max = 1, .redirects = true, .url = "https://host/c" };

    try fake.fetch(&followed, &sink, &response);
    try testing.expectEqualStrings("hello", sink.buffered());

    try fake.fetch(&unfollowed, &sink, &response);
    try testing.expectEqualStrings("https://host/b", response.location.slice());

    const missing = fake.fetch(&absent, &sink, &response);

    try testing.expectError(error.StatusUnexpected, missing);
    try testing.expectEqual(@as(u16, 404), response.status);
    try testing.expectEqual(@as(u32, 3), recorder.count);
}
