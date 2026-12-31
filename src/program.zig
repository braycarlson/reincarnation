const std = @import("std");

const bounded = @import("bounded");

const archive = @import("archive.zig");
const checksums = @import("checksums.zig");
const feed = @import("feed.zig");
const http = @import("http.zig");
const platform = @import("platform.zig");
const settings_module = @import("settings.zig");

const assert = std.debug.assert;
const path = std.Io.Dir.path;

const Ed25519 = std.crypto.sign.Ed25519;
const SemanticVersion = std.SemanticVersion;
const Settings = settings_module.Settings;
const SHA256 = std.crypto.hash.sha2.Sha256;

pub const Diagnostic = struct {
    status: u16,
    url: feed.URL,

    pub const empty: Diagnostic = .{ .status = 0, .url = .empty };
};

pub const CapacityError = error{
    EntriesTooMany,
    OutOfMemory,
    ProgramTooLarge,
    ResponseTooLarge,
};

pub const ReleaseError = error{
    ArchiveInvalid,
    AssetAmbiguous,
    AssetMissing,
    ChecksumsInvalid,
    DigestMismatch,
    ProbeFailed,
    ProgramMissing,
    SignatureInvalid,
    TagInvalid,
    VersionMismatch,
};

pub const InitError = settings_module.SettingsError || platform.ResolveError;
pub const RelaunchError = platform.RelaunchError;

pub const UpdateError = http.TransportError ||
    ReleaseError ||
    CapacityError ||
    platform.MoveError;

pub const Error = InitError || UpdateError || RelaunchError;

const Sibling = bounded.BufferType(sibling_bytes_max);

const Siblings = struct {
    download: Sibling,
    old: Sibling,
    staged: Sibling,
};

const Executable = bounded.BufferType(executable_bytes_max);

pub const archive_bytes_max: u64 = 256 * 1024 * 1024;
pub const arguments_count_max: u32 = 16;
pub const checksums_bytes_max: u32 = checksums.text_bytes_max;
pub const executable_bytes_max: u32 = 4096;
pub const probe_argument = "--update-probe";
pub const update_stack_bytes: u32 = 1024 * 1024;
pub const program_bytes_max: u64 = 512 * 1024 * 1024;

const probe_output_bytes_max: u32 = 64;
const read_options: std.Io.Dir.OpenFileOptions = .{ .mode = .read_only };
const sha256_options: SHA256.Options = .{};
const sibling_bytes_max: u32 = executable_bytes_max + 64;
const signature_length = Ed25519.Signature.encoded_length;
const stat_options: std.Io.Dir.StatFileOptions = .{ .follow_symlinks = true };
const suffix_download = ".download";
const suffix_old = ".old";
const suffix_staged = ".staged";
const write_buffer_bytes: u32 = 16 * 1024;

comptime {
    assert(signature_length == 64);
    assert(checksums_bytes_max <= std.math.maxInt(u32));
    assert(program_bytes_max > archive_bytes_max);
}

pub fn ProgramType(comptime Transport: type) type {
    comptime assert_transport(Transport);

    return struct {
        diagnostic: Diagnostic,
        executable: Executable,
        io: std.Io,
        key: Ed25519.PublicKey,
        settings: Settings,
        text: [checksums_bytes_max]u8,
        transport: Transport,
        transport_options: Transport.Options,
        version: SemanticVersion,

        const Program = @This();

        pub const Outcome = union(enum) {
            current: SemanticVersion,
            installed: SemanticVersion,
        };

        pub const Options = struct {
            executable: ?[]const u8 = null,
            transport: Transport.Options = .{},
        };

        pub fn init(
            program: *Program,
            io: std.Io,
            settings: *const Settings,
            options: Options,
        ) InitError!void {
            assert(settings_module.key_hex_length == 64);
            assert(executable_bytes_max > 0);

            const key = try settings_module.key_parse(settings.key);

            try settings_module.name_check(settings.name);
            try settings_module.releases_check(settings.releases);

            const version = try settings_module.version_parse(settings.version);

            if (explicit_empty(options.executable)) return error.ExecutableUnavailable;

            try program.executable_set(io, options.executable);

            program.key = key;
            program.settings = settings.*;
            program.version = version;
            program.diagnostic = .empty;
            program.io = io;
            program.transport_options = options.transport;

            assert(program.executable.count() > 0);
        }

        pub fn update(program: *Program) UpdateError!Outcome {
            assert(program.executable.count() > 0);
            assert(program.settings.name.len > 0);

            program.diagnostic = .empty;

            var siblings: Siblings = undefined;

            siblings_compute(program.executable.slice(), &siblings);
            siblings_delete(program.io, &siblings);

            const transport = &program.transport;

            transport.init(program.io, &program.transport_options);
            defer transport.deinit();

            var tag: feed.Tag = undefined;

            try program.tag_fetch(transport, &tag);

            if (tag.version.order(program.version) != .gt) return .{ .current = tag.version };

            try program.release_install(transport, &tag, &siblings);

            return .{ .installed = tag.version };
        }

        pub fn relaunch(program: *const Program, arguments: []const []const u8) RelaunchError {
            assert(arguments.len <= arguments_count_max);
            assert(program.executable.count() > 0);

            var argv: [arguments_count_max + 1][]const u8 = undefined;

            argv[0] = program.executable.slice();

            for (arguments, 1..) |argument, index| argv[index] = argument;

            return platform.Native.relaunch(program.io, argv[0 .. arguments.len + 1]);
        }

        fn executable_set(program: *Program, io: std.Io, explicit: ?[]const u8) InitError!void {
            if (explicit) |text| assert(text.len > 0);

            var buffer: [executable_bytes_max]u8 = undefined;
            const executable = try platform.Native.executable_resolve(io, explicit, &buffer);

            program.executable = .empty;

            program.executable.set(executable) catch return error.ExecutableUnavailable;

            assert(program.executable.count() == executable.len);
        }

        fn tag_fetch(program: *Program, transport: *Transport, tag: *feed.Tag) UpdateError!void {
            assert(program.settings.releases.len > 0);
            assert(feed.tag_bytes_max > 1);

            var url: feed.URL = .empty;
            var empty: [0]u8 = .{};
            var sink: std.Io.Writer = .fixed(&empty);

            feed.url_latest(&url, program.settings.releases);

            const request: http.Request = .{
                .bytes_max = 1,
                .redirects = false,
                .url = url.slice(),
            };

            const response = program.fetch(transport, &request, &sink) catch |err| switch (err) {
                error.WriteFailed => unreachable,
                else => |failure| return failure,
            };

            if (@divFloor(response.status, 100) != 3) return error.StatusUnexpected;
            if (!feed.tag_parse(response.location.slice(), tag)) return error.TagInvalid;
        }

        fn release_install(
            program: *Program,
            transport: *Transport,
            tag: *const feed.Tag,
            siblings: *const Siblings,
        ) UpdateError!void {
            assert(tag.text.count() > 1);
            assert(siblings.staged.count() > 0);

            errdefer siblings_delete(program.io, siblings);

            var asset: checksums.Asset = undefined;

            {
                const download = try file_create(program.io, siblings.download.slice());
                defer download.close(program.io);

                var write_buffer: [write_buffer_bytes]u8 = undefined;
                var file_writer = download.writer(program.io, &write_buffer);

                asset = try program.checksums_fetch(transport, tag, &program.text);

                try program.archive_fetch(transport, tag, &asset, &file_writer);
            }

            try program.program_stage(siblings, &asset);
            try program.probe(siblings.staged.slice(), tag.version);

            const paths: platform.Install = .{
                .executable = program.executable.slice(),
                .old = siblings.old.slice(),
                .staged = siblings.staged.slice(),
            };

            try platform.Native.install(program.io, &paths);

            file_delete(program.io, siblings.download.slice());
        }

        fn checksums_fetch(
            program: *Program,
            transport: *Transport,
            tag: *const feed.Tag,
            text: []u8,
        ) UpdateError!checksums.Asset {
            assert(text.len == checksums_bytes_max);
            assert(tag.text.count() > 1);

            var url: feed.URL = .empty;
            var text_sink: std.Io.Writer = .fixed(text);
            var signature_bytes: [signature_length]u8 = undefined;
            var signature_sink: std.Io.Writer = .fixed(&signature_bytes);

            const release: feed.Release = .{
                .releases = program.settings.releases,
                .tag = tag.text.slice(),
            };

            feed.url_release(&url, &release, checksums.file_name);
            try program.fetch_fixed(transport, url.slice(), &text_sink);

            feed.url_release(&url, &release, checksums.signature_file_name);
            try program.fetch_fixed(transport, url.slice(), &signature_sink);

            if (signature_sink.buffered().len != signature_length) return error.SignatureInvalid;

            const sums = text_sink.buffered();
            const signature = Ed25519.Signature.fromBytes(signature_bytes);

            signature.verify(sums, program.key) catch return error.SignatureInvalid;

            var suffix: feed.AssetName = .empty;

            feed.asset_suffix(&suffix, &platform.native);

            const query: checksums.Query = .{
                .name = program.settings.name,
                .suffix = suffix.slice(),
            };

            const asset = try checksums.find(sums, &query);

            if (asset.version.order(tag.version) != .eq) return error.VersionMismatch;
            if (asset.name.len > feed.asset_bytes_max) return error.ChecksumsInvalid;

            return asset;
        }

        fn archive_fetch(
            program: *Program,
            transport: *Transport,
            tag: *const feed.Tag,
            asset: *const checksums.Asset,
            file_writer: *std.Io.File.Writer,
        ) UpdateError!void {
            assert(asset.name.len > 0);
            assert(asset.name.len <= feed.asset_bytes_max);

            var url: feed.URL = .empty;
            var hash_buffer: [write_buffer_bytes]u8 = undefined;
            var hashed = file_writer.interface.hashed(SHA256.init(sha256_options), &hash_buffer);

            const release: feed.Release = .{
                .releases = program.settings.releases,
                .tag = tag.text.slice(),
            };

            feed.url_release(&url, &release, asset.name);

            const request: http.Request = .{
                .bytes_max = archive_bytes_max,
                .redirects = true,
                .url = url.slice(),
            };

            _ = program.fetch(transport, &request, &hashed.writer) catch |err| switch (err) {
                error.WriteFailed => return write_error(file_writer),
                else => |failure| return failure,
            };

            hashed.writer.flush() catch return write_error(file_writer);
            file_writer.end() catch return write_error(file_writer);

            const digest = hashed.hasher.finalResult();

            if (!std.mem.eql(u8, &digest, &asset.digest)) return error.DigestMismatch;
        }

        fn program_stage(
            program: *Program,
            siblings: *const Siblings,
            asset: *const checksums.Asset,
        ) UpdateError!void {
            assert(siblings.download.count() > 0);
            assert(asset.name.len > 0);

            const directory = std.Io.Dir.cwd();
            const io = program.io;
            const executable = program.executable.slice();

            const stat = directory.statFile(io, executable, stat_options) catch |err| {
                return platform.move_error_of(err);
            };

            const download = directory.openFile(
                io,
                siblings.download.slice(),
                read_options,
            ) catch |err| return platform.move_error_of(err);

            defer download.close(io);

            const staged = directory.createFile(io, siblings.staged.slice(), .{
                .permissions = stat.permissions,
            }) catch |err| return platform.move_error_of(err);

            defer staged.close(io);

            staged.setPermissions(io, stat.permissions) catch |err| {
                return platform.move_error_of(err);
            };

            var entry: feed.EntryName = .empty;

            feed.entry_name(
                &entry,
                &.{ .asset = asset.name, .program = program.settings.name },
                &platform.native,
            );

            var read_buffer: [archive.read_buffer_bytes]u8 = undefined;
            var write_buffer: [write_buffer_bytes]u8 = undefined;
            var download_reader = download.reader(io, &read_buffer);
            var staged_writer = staged.writer(io, &write_buffer);
            const size = try program_extract(&download_reader, &staged_writer, entry.slice());

            assert(size > 0);

            staged.sync(io) catch |err| return platform.move_error_of(err);
        }

        fn probe(program: *Program, staged: []const u8, version: SemanticVersion) UpdateError!void {
            assert(staged.len > 0);
            assert(version.pre == null);

            const argv = [_][]const u8{ staged, probe_argument };

            var child = std.process.spawn(program.io, .{
                .argv = &argv,
                .stderr = .inherit,
                .stdin = .inherit,
                .stdout = .pipe,
            }) catch return error.ProbeFailed;

            var output: [probe_output_bytes_max]u8 = undefined;
            const count = try probe_read(program.io, &child, &output);

            try probe_wait(program.io, &child);

            var expected: [probe_output_bytes_max]u8 = undefined;

            const text = std.mem.print(&expected, "{d}.{d}.{d}\n", .{
                version.major,
                version.minor,
                version.patch,
            }) catch return error.ProbeFailed;

            if (!std.mem.eql(u8, output[0..count], text)) return error.ProbeFailed;
        }

        fn fetch(
            program: *Program,
            transport: *Transport,
            request: *const http.Request,
            sink: *std.Io.Writer,
        ) http.FetchError!http.Response {
            assert(request.url.len <= feed.url_bytes_max);
            assert(request.bytes_max > 0);

            var response: http.Response = .empty;

            program.diagnostic.status = 0;

            program.diagnostic.url.set(request.url) catch |err| switch (err) {
                error.Overflow => unreachable,
            };

            transport.fetch(request, sink, &response) catch |err| {
                program.diagnostic.status = response.status;

                return err;
            };

            program.diagnostic.status = response.status;

            return response;
        }

        fn fetch_fixed(
            program: *Program,
            transport: *Transport,
            url: []const u8,
            sink: *std.Io.Writer,
        ) UpdateError!void {
            assert(url.len > 0);
            assert(sink.buffer.len > 0);

            const request: http.Request = .{
                .bytes_max = sink.buffer.len,
                .redirects = true,
                .url = url,
            };

            _ = program.fetch(transport, &request, sink) catch |err| switch (err) {
                error.WriteFailed => unreachable,
                else => |failure| return failure,
            };
        }
    };
}

fn assert_transport(comptime Transport: type) void {
    assert(@hasDecl(Transport, "Options"));
    assert(@typeInfo(Transport) == .@"struct");

    const Init = fn (*Transport, std.Io, *const Transport.Options) void;
    const Deinit = fn (*Transport) void;

    const Fetch = fn (
        *Transport,
        *const http.Request,
        *std.Io.Writer,
        *http.Response,
    ) http.FetchError!void;

    const name = @typeName(Transport);

    const prefix = "reincarnation: " ++ name;

    if (@TypeOf(Transport.init) != Init) @compileError(prefix ++ ".init has the wrong type");
    if (@TypeOf(Transport.deinit) != Deinit) @compileError(prefix ++ ".deinit has the wrong type");
    if (@TypeOf(Transport.fetch) != Fetch) @compileError(prefix ++ ".fetch has the wrong type");
}

fn explicit_empty(explicit: ?[]const u8) bool {
    if (explicit == null) return false;

    return explicit.?.len == 0;
}

fn siblings_compute(executable: []const u8, siblings: *Siblings) void {
    assert(executable.len > 0);
    assert(executable.len <= executable_bytes_max);

    const directory = path.dirname(executable) orelse unreachable;
    const file = path.basename(executable);
    const suffix = platform.native.suffix;
    const stem = if (std.mem.endsWith(u8, file, suffix)) file[0 .. file.len - suffix.len] else file;

    assert(file.len > 0);

    sibling_join(&siblings.download, &.{ directory, path.sep_str, ".", file, suffix_download });
    sibling_join(&siblings.old, &.{ directory, path.sep_str, ".", file, suffix_old });
    sibling_join(&siblings.staged, &.{ directory, path.sep_str, ".", stem, suffix_staged, suffix });
}

fn sibling_join(sibling: *Sibling, parts: []const []const u8) void {
    assert(parts.len > 0);
    assert(parts.len <= 8);

    sibling.* = .empty;

    for (parts) |part| {
        sibling.push(part) catch |err| switch (err) {
            error.Overflow => unreachable,
        };
    }
}

fn siblings_delete(io: std.Io, siblings: *const Siblings) void {
    assert(siblings.download.count() > 0);
    assert(siblings.staged.count() > 0);

    file_delete(io, siblings.download.slice());
    file_delete(io, siblings.staged.slice());

    if (platform.native.format == .zip) file_delete(io, siblings.old.slice());
}

fn file_delete(io: std.Io, file_path: []const u8) void {
    assert(file_path.len > 0);
    assert(path.isAbsolute(file_path));

    file_delete_attempt(io, file_path) catch |err| switch (err) {
        error.DeleteFailed => return,
    };
}

fn file_delete_attempt(io: std.Io, file_path: []const u8) error{DeleteFailed}!void {
    assert(file_path.len > 0);
    assert(path.isAbsolute(file_path));

    return std.Io.Dir.cwd().deleteFile(io, file_path) catch return error.DeleteFailed;
}

fn file_create(io: std.Io, file_path: []const u8) platform.MoveError!std.Io.File {
    assert(file_path.len > 0);
    assert(path.isAbsolute(file_path));

    return std.Io.Dir.cwd().createFile(io, file_path, .{ .truncate = true }) catch |err| {
        return platform.move_error_of(err);
    };
}

fn program_extract(
    download: *std.Io.File.Reader,
    staged: *std.Io.File.Writer,
    entry: []const u8,
) UpdateError!u64 {
    assert(entry.len > 0);
    assert(program_bytes_max > 0);

    const extraction: archive.Extraction = .{
        .entry = entry,
        .format = platform.native.format,
        .size_max = program_bytes_max,
    };

    const size = archive.extract(download, &extraction, &staged.interface) catch |err| {
        return switch (err) {
            error.WriteFailed => write_error(staged),
            error.ReadFailed => error.FileSystemFailed,
            else => |failure| failure,
        };
    };

    staged.end() catch return write_error(staged);

    return size;
}

fn probe_read(
    io: std.Io,
    child: *std.process.Child,
    output: *[probe_output_bytes_max]u8,
) UpdateError!u32 {
    assert(child.stdout != null);
    assert(output.len == probe_output_bytes_max);

    var read_buffer: [probe_output_bytes_max]u8 = undefined;
    var reader = child.stdout.?.readerStreaming(io, &read_buffer);

    const count = reader.interface.readSliceShort(output) catch {
        child.kill(io);

        return error.ProbeFailed;
    };

    if (count == output.len) {
        child.kill(io);

        return error.ProbeFailed;
    }

    assert(count < output.len);

    return @intCast(count);
}

fn probe_wait(io: std.Io, child: *std.process.Child) error{ProbeFailed}!void {
    const term = child.wait(io) catch return error.ProbeFailed;

    assert(child.id == null);

    switch (term) {
        .exited => |code| if (code != 0) return error.ProbeFailed,
        else => return error.ProbeFailed,
    }
}

fn write_error(file_writer: *const std.Io.File.Writer) platform.MoveError {
    assert(file_writer.interface.buffer.len > 0);

    const failure = file_writer.err orelse return error.FileSystemFailed;

    return platform.move_error_of(failure);
}

const testing = std.testing;

const FakeTransport = @import("testing/fake_transport.zig");

test ProgramType {
    const TestProgram = ProgramType(FakeTransport);

    var temporary = testing.tmpDir(.{ .access_sub_paths = true });
    defer temporary.cleanup();

    try temporary.dir.writeFile(testing.io, .{ .sub_path = "demo", .data = "old" });

    var executable_buffer: [executable_bytes_max]u8 = undefined;
    const length = try temporary.dir.realPathFile(testing.io, "demo", &executable_buffer);

    var recorder: FakeTransport.Recorder = .empty;

    const routes = [_]FakeTransport.Route{.{
        .location = "https://github.com/owner/demo/releases/download/v1.0.0/SHA256SUMS",
        .status = 302,
        .url = "https://github.com/owner/demo/releases/latest/download/SHA256SUMS",
    }};

    const settings: Settings = .{
        .key = "98d6f1aedd8c245063acbe6402c1789ff2eaf0df98290be8c2b79db80bb56b4d",
        .name = "demo",
        .releases = "https://github.com/owner/demo/releases",
        .version = "1.0.0",
    };

    var program: TestProgram = undefined;

    try program.init(testing.io, &settings, .{
        .executable = executable_buffer[0..length],
        .transport = .{ .recorder = &recorder, .routes = &routes },
    });

    const outcome = try program.update();

    try testing.expectEqual(@as(usize, 1), outcome.current.major);
    try testing.expectEqual(@as(u32, 1), recorder.count);
    try testing.expectEqual(@as(u16, 302), program.diagnostic.status);
}

test "init refuses a malformed setting before it touches the file system" {
    const TestProgram = ProgramType(FakeTransport);

    const settings: Settings = .{
        .key = "00",
        .name = "demo",
        .releases = "https://github.com/owner/demo/releases",
        .version = "1.0.0",
    };

    var program: TestProgram = undefined;

    const result = program.init(testing.io, &settings, .{ .executable = "/nonexistent/demo" });

    try testing.expectError(error.KeyInvalid, result);
}

test siblings_compute {
    var siblings: Siblings = undefined;

    const executable = if (platform.native.format == .zip) "C:\\apps\\demo.exe" else "/opt/demo";

    siblings_compute(executable, &siblings);

    if (platform.native.format == .zip) {
        try testing.expectEqualStrings("C:\\apps\\.demo.exe.download", siblings.download.slice());
        try testing.expectEqualStrings("C:\\apps\\.demo.exe.old", siblings.old.slice());
        try testing.expectEqualStrings("C:\\apps\\.demo.staged.exe", siblings.staged.slice());
    } else {
        try testing.expectEqualStrings("/opt/.demo.download", siblings.download.slice());
        try testing.expectEqualStrings("/opt/.demo.old", siblings.old.slice());
        try testing.expectEqualStrings("/opt/.demo.staged", siblings.staged.slice());
    }
}
