const std = @import("std");

const bounded = @import("bounded");

const assert = std.debug.assert;

pub const HTTP = struct {
    client: std.http.Client,
    fixed_buffer: std.heap.FixedBufferAllocator,
    memory: [memory_bytes]u8,
    redirect_buffer: [redirect_bytes_max]u8,
    transfer_buffer: [transfer_bytes]u8,

    pub const Options = struct {};

    pub fn init(transport: *HTTP, io: std.Io, _: *const Options) void {
        comptime assert(@sizeOf(Options) == 0);

        transport.fixed_buffer = .init(&transport.memory);
        transport.client = .{ .allocator = transport.fixed_buffer.allocator(), .io = io };

        assert(transport.fixed_buffer.end_index == 0);
        assert(transport.redirect_buffer.len == redirect_bytes_max);
    }

    pub fn deinit(transport: *HTTP) void {
        assert(transport.transfer_buffer.len == transfer_bytes);
        assert(transport.fixed_buffer.end_index <= memory_bytes);

        transport.client.deinit();
        transport.fixed_buffer.reset();
    }

    pub fn fetch(
        transport: *HTTP,
        request: *const Request,
        sink: *std.Io.Writer,
        response: *Response,
    ) FetchError!void {
        assert(request.url.len > 0);
        assert(request.bytes_max > 0);

        response.* = .empty;

        const uri = std.Uri.parse(request.url) catch return error.ResponseInvalid;
        const behavior: Behavior = if (request.redirects) redirects_followed else .unhandled;

        var outgoing = transport.client.request(.GET, uri, .{
            .headers = .{ .accept_encoding = .{ .override = "identity" } },
            .keep_alive = true,
            .redirect_behavior = behavior,
        }) catch |err| return failure_of(err);

        defer outgoing.deinit();

        outgoing.sendBodiless() catch return error.ConnectionFailed;

        const redirect_buffer: []u8 = if (request.redirects) &transport.redirect_buffer else &.{};
        var incoming = outgoing.receiveHead(redirect_buffer) catch |err| return failure_of(err);

        response.status = @backingInt(incoming.head.status);

        return transport.body_read(&incoming, request, sink, response);
    }

    fn body_read(
        transport: *HTTP,
        incoming: *std.http.Client.Response,
        request: *const Request,
        sink: *std.Io.Writer,
        response: *Response,
    ) FetchError!void {
        assert(response.status == @backingInt(incoming.head.status));
        assert(response.location.count() == 0);

        const head = &incoming.head;

        if (!request.redirects) {
            const location = head.location orelse return;

            response.location.set(location) catch return error.ResponseInvalid;

            assert(response.location.count() == location.len);

            return;
        }

        if (head.status != .ok) return error.StatusUnexpected;
        if (head.content_encoding != .identity) return error.ResponseInvalid;

        const length = head.content_length orelse return error.ResponseInvalid;

        if (length > request.bytes_max) return error.ResponseTooLarge;

        const body = incoming.reader(&transport.transfer_buffer);

        body.streamExact64(sink, length) catch |err| switch (err) {
            error.WriteFailed => return error.WriteFailed,
            error.EndOfStream, error.ReadFailed => return error.ConnectionFailed,
        };
    }
};

pub const Request = struct {
    bytes_max: u64,
    redirects: bool,
    url: []const u8,
};

pub const Response = struct {
    location: Location,
    status: u16,

    pub const empty: Response = .{ .location = .empty, .status = 0 };
};

pub const TransportError = error{
    Canceled,
    ConnectionFailed,
    ResponseInvalid,
    StatusUnexpected,
};

pub const FetchError = TransportError || error{
    OutOfMemory,
    ResponseTooLarge,
    WriteFailed,
};

const Behavior = std.http.Client.Request.RedirectBehavior;

pub const Location = bounded.BufferType(location_bytes_max);

pub const location_bytes_max: u32 = 2048;
pub const memory_bytes: u32 = 4 * 1024 * 1024;
pub const redirect_bytes_max: u32 = 8192;

const redirects_followed: Behavior = @fromBackingInt(3);
const transfer_bytes: u32 = 16 * 1024;

comptime {
    assert(redirect_bytes_max >= 8000);
    assert(location_bytes_max < redirect_bytes_max);
}

fn failure_of(err: anyerror) FetchError {
    assert(@errorName(err).len > 0);

    return switch (err) {
        error.Canceled => error.Canceled,
        error.OutOfMemory => error.OutOfMemory,
        else => error.ConnectionFailed,
    };
}

const testing = std.testing;

test failure_of {
    try testing.expectEqual(error.Canceled, failure_of(error.Canceled));
    try testing.expectEqual(error.OutOfMemory, failure_of(error.OutOfMemory));
    try testing.expectEqual(error.ConnectionFailed, failure_of(error.ConnectionRefused));
}
