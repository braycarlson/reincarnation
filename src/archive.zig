const std = @import("std");

const assert = std.debug.assert;

pub const Format = enum {
    tar_gzip,
    zip,

    pub fn extension(format: Format) []const u8 {
        const result = switch (format) {
            .tar_gzip => ".tar.gz",
            .zip => ".zip",
        };

        assert(result[0] == '.');

        return result;
    }
};

pub const Extraction = struct {
    entry: []const u8,
    format: Format,
    size_max: u64,
};

pub const ArchiveError = error{
    ArchiveInvalid,
    EntriesTooMany,
    ProgramMissing,
    ProgramTooLarge,
};

pub const ExtractError = ArchiveError || error{
    ReadFailed,
    WriteFailed,
};

pub const entry_count_max: u32 = 4096;
pub const entry_name_bytes_max: u32 = 4096;
pub const read_buffer_bytes: u32 = 16 * 1024;

const filename_options: std.zip.ExtractOptions = .{ .allow_backslashes = false };

comptime {
    assert(entry_count_max > 0);
    assert(entry_name_bytes_max >= 256);
}

pub fn extract(
    file_reader: *std.Io.File.Reader,
    extraction: *const Extraction,
    sink: *std.Io.Writer,
) ExtractError!u64 {
    assert(file_reader.interface.buffer.len == read_buffer_bytes);
    assert(extraction.entry.len > 0);
    assert(extraction.size_max > 0);

    if (extraction.entry.len > entry_name_bytes_max) return error.ProgramMissing;

    const size = switch (extraction.format) {
        .tar_gzip => try tar_extract(file_reader, extraction, sink),
        .zip => try zip_extract(file_reader, extraction, sink),
    };

    assert(size > 0);
    assert(size <= extraction.size_max);

    return size;
}

fn tar_extract(
    file_reader: *std.Io.File.Reader,
    extraction: *const Extraction,
    sink: *std.Io.Writer,
) ExtractError!u64 {
    assert(extraction.format == .tar_gzip);
    assert(extraction.entry.len <= entry_name_bytes_max);

    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var name_buffer: [entry_name_bytes_max]u8 = undefined;
    var link_buffer: [entry_name_bytes_max]u8 = undefined;
    var decompress = std.compress.flate.Decompress.init(&file_reader.interface, .gzip, &window);

    var iterator = std.tar.Iterator.init(&decompress.reader, .{
        .file_name_buffer = &name_buffer,
        .link_name_buffer = &link_buffer,
    });

    for (0..entry_count_max) |_| {
        const next = iterator.next() catch return read_error(file_reader);
        const entry = next orelse return error.ProgramMissing;

        if (!std.mem.eql(u8, entry.name, extraction.entry)) continue;
        if (entry.kind != .file) return error.ArchiveInvalid;
        if (entry.size == 0) return error.ArchiveInvalid;
        if (entry.size > extraction.size_max) return error.ProgramTooLarge;

        iterator.streamRemaining(entry, sink) catch |err| switch (err) {
            error.WriteFailed => return error.WriteFailed,
            error.EndOfStream, error.ReadFailed => return read_error(file_reader),
        };

        return entry.size;
    }

    return error.EntriesTooMany;
}

fn zip_extract(
    file_reader: *std.Io.File.Reader,
    extraction: *const Extraction,
    sink: *std.Io.Writer,
) ExtractError!u64 {
    assert(extraction.format == .zip);
    assert(extraction.entry.len <= entry_name_bytes_max);

    var name_buffer: [entry_name_bytes_max]u8 = undefined;
    var iterator = std.zip.Iterator.init(file_reader) catch return read_error(file_reader);

    for (0..entry_count_max) |_| {
        const next = iterator.next() catch return read_error(file_reader);
        const entry = next orelse return error.ProgramMissing;

        if (entry.filename_len != extraction.entry.len) continue;

        const name = entry.getFilename(file_reader, &name_buffer, filename_options) catch {
            return read_error(file_reader);
        };

        assert(name.len == extraction.entry.len);

        if (!std.mem.eql(u8, name, extraction.entry)) continue;
        if (entry.uncompressed_size == 0) return error.ArchiveInvalid;
        if (entry.uncompressed_size > extraction.size_max) return error.ProgramTooLarge;

        entry.extractTo(file_reader, sink) catch |err| switch (err) {
            error.WriteFailed => return error.WriteFailed,
            else => return read_error(file_reader),
        };

        return entry.uncompressed_size;
    }

    return error.EntriesTooMany;
}

fn read_error(file_reader: *const std.Io.File.Reader) ExtractError {
    assert(file_reader.interface.buffer.len == read_buffer_bytes);

    if (file_reader.err != null) return error.ReadFailed;

    return error.ArchiveInvalid;
}

const testing = std.testing;

const fixture_digest = "d585805db01af74f73ba61347e0980e0557116f6d10aa507910decb118856f1c";
const fixture_directory = "src/fixtures/";
const fixture_linux = fixture_directory ++ "demo.tar.gz";
const fixture_size: u64 = 210000;
const fixture_windows = fixture_directory ++ "demo.zip";
const sha256_options: std.crypto.hash.sha2.Sha256.Options = .{};

fn fixture_extract(path: []const u8, extraction: *const Extraction) !u64 {
    assert(std.mem.startsWith(u8, path, fixture_directory));

    const directory = std.Io.Dir.cwd();
    const file = try directory.openFile(testing.io, path, .{ .mode = .read_only });
    defer file.close(testing.io);

    var read_buffer: [read_buffer_bytes]u8 = undefined;
    var file_reader = file.reader(testing.io, &read_buffer);
    var allocating: std.Io.Writer.Allocating = .init(testing.allocator);
    defer allocating.deinit();

    const size = try extract(&file_reader, extraction, &allocating.writer);

    try testing.expectEqual(@as(usize, @intCast(size)), allocating.written().len);

    if (size == fixture_size) {
        var digest: [32]u8 = undefined;

        std.crypto.hash.sha2.Sha256.hash(allocating.written(), &digest, sha256_options);

        const text = std.fmt.bytesToHex(digest, .lower);

        try testing.expectEqualStrings(fixture_digest, &text);
    }

    return size;
}

test extract {
    const linux: Extraction = .{
        .entry = "demo-v1.2.3-x86_64-linux/demo",
        .format = .tar_gzip,
        .size_max = 1024 * 1024,
    };

    const windows: Extraction = .{
        .entry = "demo-v1.2.3-x86_64-windows/demo.exe",
        .format = .zip,
        .size_max = 1024 * 1024,
    };

    try testing.expectEqual(fixture_size, try fixture_extract(fixture_linux, &linux));
    try testing.expectEqual(fixture_size, try fixture_extract(fixture_windows, &windows));
}

test "a symbolic link is not a program" {
    const extraction: Extraction = .{
        .entry = "demo-v1.2.3-x86_64-linux/link",
        .format = .tar_gzip,
        .size_max = 1024 * 1024,
    };

    try testing.expectError(error.ArchiveInvalid, fixture_extract(fixture_linux, &extraction));
}

test "a long name past the tar header is found through the GNU long name record" {
    const name: [150]u8 = @splat('n');
    const entry = "demo-v1.2.3-x86_64-linux/" ++ name;

    const extraction: Extraction = .{ .entry = entry, .format = .tar_gzip, .size_max = 16 };

    try testing.expectEqual(@as(u64, 5), try fixture_extract(fixture_linux, &extraction));
}

test "a missing or oversize program is refused" {
    const missing: Extraction = .{
        .entry = "demo-v1.2.3-x86_64-linux/other",
        .format = .tar_gzip,
        .size_max = 1024 * 1024,
    };

    const oversize: Extraction = .{
        .entry = "demo-v1.2.3-x86_64-windows/demo.exe",
        .format = .zip,
        .size_max = fixture_size - 1,
    };

    try testing.expectError(error.ProgramMissing, fixture_extract(fixture_linux, &missing));
    try testing.expectError(error.ProgramTooLarge, fixture_extract(fixture_windows, &oversize));
}

test "a truncated archive is invalid rather than a read failure" {
    var temporary = testing.tmpDir(.{ .access_sub_paths = true });
    defer temporary.cleanup();

    const source = try std.Io.Dir.cwd().readFileAlloc(
        testing.io,
        fixture_linux,
        testing.allocator,
        .limited(1024 * 1024),
    );

    defer testing.allocator.free(source);

    try temporary.dir.writeFile(testing.io, .{ .sub_path = "cut.tar.gz", .data = source[0..4096] });

    const file = try temporary.dir.openFile(testing.io, "cut.tar.gz", .{ .mode = .read_only });
    defer file.close(testing.io);

    const extraction: Extraction = .{
        .entry = "demo-v1.2.3-x86_64-linux/demo",
        .format = .tar_gzip,
        .size_max = 1024 * 1024,
    };

    var read_buffer: [read_buffer_bytes]u8 = undefined;
    var file_reader = file.reader(testing.io, &read_buffer);
    var discarding: std.Io.Writer.Discarding = .init(&.{});

    const result = extract(&file_reader, &extraction, &discarding.writer);

    try testing.expectError(error.ArchiveInvalid, result);
}
