const std = @import("std");

const manifest = @import("manifest");

const FakeTransport = @import("testing/fake_transport.zig");
const platform = @import("platform.zig");
const program_module = @import("program.zig");
const Release = @import("testing/release.zig");

const assert = std.debug.assert;
const testing = std.testing;

const TestProgram = program_module.ProgramType(FakeTransport);

const Executable = struct {
    content: []const u8,
    name: []const u8,
};

const Run = struct {
    fixture: *Fixture,
    outcome: anyerror!TestProgram.Outcome,
    release: *const Release,

    fn update(run: *Run) void {
        assert(run.fixture.executable_length > 0);
        assert(run.release.routes.len == Release.route_count);

        run.outcome = run.fixture.update(run.release, "1.0.0");
    }
};

const Fixture = struct {
    directory: std.Io.Dir,
    executable: [program_module.executable_bytes_max]u8,
    executable_length: usize,
    helper: []u8,
    temporary: testing.TmpDir,

    fn init(fixture: *Fixture, executable: *const Executable) !void {
        assert(executable.name.len > 0);
        assert(executable.content.len > 0);

        fixture.temporary = testing.tmpDir(.{ .access_sub_paths = true });
        errdefer fixture.temporary.cleanup();

        fixture.directory = fixture.temporary.dir;
        fixture.helper = try helper_read();
        errdefer testing.allocator.free(fixture.helper);

        try fixture.executable_write(executable);

        fixture.executable_length = try fixture.directory.realPathFile(
            testing.io,
            executable.name,
            &fixture.executable,
        );

        assert(std.Io.Dir.path.isAbsolute(fixture.executable_path()));
    }

    fn deinit(fixture: *Fixture) void {
        assert(fixture.helper.len > 0);
        assert(fixture.executable_length > 0);

        testing.allocator.free(fixture.helper);
        fixture.temporary.cleanup();
    }

    fn executable_path(fixture: *const Fixture) []const u8 {
        assert(fixture.executable_length > 0);
        assert(fixture.executable_length <= fixture.executable.len);

        return fixture.executable[0..fixture.executable_length];
    }

    fn update(
        fixture: *Fixture,
        release: *const Release,
        version: []const u8,
    ) !TestProgram.Outcome {
        assert(version.len > 0);
        assert(release.routes.len == Release.route_count);

        var recorder: FakeTransport.Recorder = .empty;
        var program: TestProgram = undefined;

        try program.init(testing.io, &.{
            .key = &release.key,
            .name = "demo",
            .releases = releases,
            .version = version,
        }, .{
            .executable = fixture.executable_path(),
            .transport = .{ .recorder = &recorder, .routes = &release.routes },
        });

        try testing.expectEqualStrings(fixture.executable_path(), program.executable.slice());

        return program.update();
    }

    fn content_expect(fixture: *const Fixture, expected: *const Executable) !void {
        assert(expected.name.len > 0);

        const content = try fixture.directory.readFileAlloc(
            testing.io,
            expected.name,
            testing.allocator,
            .limited(64 * 1024 * 1024),
        );

        defer testing.allocator.free(content);

        try testing.expectEqualSlices(u8, expected.content, content);
    }

    fn leftovers_expect(fixture: *const Fixture) !void {
        const names = [_][]const u8{ ".demo" ++ suffix ++ ".download", ".demo.staged" ++ suffix };

        for (names) |name| {
            const result = fixture.directory.access(testing.io, name, access_options);

            try testing.expectError(error.FileNotFound, result);
        }
    }

    fn executable_write(fixture: *const Fixture, executable: *const Executable) !void {
        assert(executable.name.len > 0);
        assert(executable.content.len > 0);

        const stat = try std.Io.Dir.cwd().statFile(testing.io, manifest.helper_path, stat_options);
        const create_options: std.Io.Dir.CreateFileOptions = .{ .permissions = stat.permissions };
        const file = try fixture.directory.createFile(testing.io, executable.name, create_options);
        defer file.close(testing.io);

        try file.setPermissions(testing.io, stat.permissions);
        try file.writeStreamingAll(testing.io, executable.content);
    }

    fn marker_wait(fixture: *const Fixture) !void {
        for (0..200) |_| {
            var buffer: [32]u8 = undefined;
            const read = fixture.directory.readFile(testing.io, "marker", &buffer);

            const content = read catch |err| switch (err) {
                error.FileNotFound => {
                    try std.Io.sleep(testing.io, .fromMilliseconds(50), .awake);

                    continue;
                },
                else => return err,
            };

            try testing.expectEqualStrings("relaunched", content);

            return;
        }

        return error.MarkerMissing;
    }

    fn path_of(fixture: *const Fixture, name: []const u8, buffer: []u8) ![]const u8 {
        assert(name.len > 0);
        assert(buffer.len > 0);

        const length = try fixture.directory.realPathFile(testing.io, name, buffer);
        const result = buffer[0..length];

        assert(std.Io.Dir.path.isAbsolute(result));

        return result;
    }

    fn release_build(fixture: *const Fixture, release: *Release, version: []const u8) !void {
        assert(fixture.helper.len > 0);
        assert(version.len > 0);

        try release.init(testing.allocator, &.{
            .name = "demo",
            .program = fixture.helper,
            .releases = releases,
            .version = version,
        });
    }
};

const access_options: std.Io.Dir.AccessOptions = .{ .follow_symlinks = true };
const content_old = "old program";
const executable_name = "demo" ++ suffix;
const executable_old: Executable = .{ .content = content_old, .name = executable_name };
const releases = "https://github.com/owner/demo/releases";
const stat_options: std.Io.Dir.StatFileOptions = .{ .follow_symlinks = true };
const suffix = platform.native.suffix;

fn helper_read() ![]u8 {
    const helper = try std.Io.Dir.cwd().readFileAlloc(
        testing.io,
        manifest.helper_path,
        testing.allocator,
        .limited(64 * 1024 * 1024),
    );

    assert(helper.len > 0);

    return helper;
}

test "an update installs a newer signed release and leaves no temporary file" {
    var fixture: Fixture = undefined;

    try fixture.init(&executable_old);
    defer fixture.deinit();

    var release: Release = undefined;

    try fixture.release_build(&release, manifest.helper_version);
    defer release.deinit(testing.allocator);

    const outcome = try fixture.update(&release, "1.0.0");
    const version = outcome.installed;
    const expected = try std.SemanticVersion.parse(manifest.helper_version);

    try testing.expectEqual(@as(usize, 1), version.major);
    try testing.expectEqual(@as(usize, 1), version.minor);
    try testing.expectEqual(std.math.Order.eq, version.order(expected));
    try fixture.content_expect(&.{ .content = fixture.helper, .name = executable_name });
    try fixture.leftovers_expect();

    if (platform.native.format == .zip) {
        try fixture.content_expect(&.{ .content = content_old, .name = ".demo.exe.old" });
    }
}

test "an update fits in the stack that update_stack_bytes states" {
    var fixture: Fixture = undefined;

    try fixture.init(&executable_old);
    defer fixture.deinit();

    var release: Release = undefined;

    try fixture.release_build(&release, manifest.helper_version);
    defer release.deinit(testing.allocator);

    var run: Run = .{ .fixture = &fixture, .outcome = error.Unset, .release = &release };

    const config: std.Thread.SpawnConfig = .{ .stack_size = program_module.update_stack_bytes };
    const thread = try std.Thread.spawn(config, Run.update, .{&run});

    thread.join();

    const outcome = try run.outcome;

    try testing.expect(outcome == .installed);
    try fixture.content_expect(&.{ .content = fixture.helper, .name = executable_name });
}

test "a release that is not newer changes nothing" {
    var fixture: Fixture = undefined;

    try fixture.init(&executable_old);
    defer fixture.deinit();

    var release: Release = undefined;

    try fixture.release_build(&release, manifest.helper_version);
    defer release.deinit(testing.allocator);

    const same = try fixture.update(&release, manifest.helper_version);
    const older = try fixture.update(&release, "9.0.0");

    try testing.expectEqual(@as(usize, 1), same.current.minor);
    try testing.expectEqual(@as(usize, 1), older.current.minor);
    try fixture.content_expect(&executable_old);
}

test "a tampered release leaves the program untouched" {
    var fixture: Fixture = undefined;

    try fixture.init(&executable_old);
    defer fixture.deinit();

    var release: Release = undefined;

    try fixture.release_build(&release, manifest.helper_version);
    defer release.deinit(testing.allocator);

    release.signature[0] ^= 1;
    const signature_tampered = fixture.update(&release, "1.0.0");
    release.signature[0] ^= 1;

    try testing.expectError(error.SignatureInvalid, signature_tampered);

    release.archive[@divFloor(release.archive.len, 2)] ^= 1;
    const archive_tampered = fixture.update(&release, "1.0.0");
    release.archive[@divFloor(release.archive.len, 2)] ^= 1;

    try testing.expectError(error.DigestMismatch, archive_tampered);

    release.routes[1].body = release.checksums[0 .. release.checksums.len - 1];
    const checksums_truncated = fixture.update(&release, "1.0.0");
    release.routes[1].body = release.checksums;

    try testing.expectError(error.SignatureInvalid, checksums_truncated);

    release.routes[0].status = 404;
    const tag_missing = fixture.update(&release, "1.0.0");
    release.routes[0].status = 302;

    try testing.expectError(error.StatusUnexpected, tag_missing);

    release.routes[0].location = "https://github.com/owner/demo/releases/download/1.2/SHA256SUMS";
    const tag_malformed = fixture.update(&release, "1.0.0");

    try testing.expectError(error.TagInvalid, tag_malformed);
    try fixture.content_expect(&executable_old);
    try fixture.leftovers_expect();
}

test "a release whose signed version disagrees with its tag is refused" {
    var fixture: Fixture = undefined;

    try fixture.init(&executable_old);
    defer fixture.deinit();

    var release: Release = undefined;
    var newer: Release = undefined;

    try fixture.release_build(&release, manifest.helper_version);
    defer release.deinit(testing.allocator);

    try fixture.release_build(&newer, "1.2.0");
    defer newer.deinit(testing.allocator);

    newer.routes[1].body = release.checksums;
    newer.routes[2].body = &release.signature;

    const outcome = fixture.update(&newer, "1.0.0");

    try testing.expectError(error.VersionMismatch, outcome);
    try fixture.content_expect(&executable_old);
    try fixture.leftovers_expect();
}

test "a release whose program reports another version fails the probe" {
    var fixture: Fixture = undefined;

    try fixture.init(&executable_old);
    defer fixture.deinit();

    var release: Release = undefined;

    try fixture.release_build(&release, "1.2.0");
    defer release.deinit(testing.allocator);

    const outcome = fixture.update(&release, "1.0.0");

    try testing.expectError(error.ProbeFailed, outcome);
    try fixture.content_expect(&executable_old);
    try fixture.leftovers_expect();
}

test "install replaces an executable while it runs" {
    const running_name = "running" ++ suffix;
    const staged_name = ".running.staged" ++ suffix;

    var fixture: Fixture = undefined;

    try fixture.init(&.{ .content = "placeholder", .name = running_name });
    defer fixture.deinit();

    try fixture.executable_write(&.{ .content = fixture.helper, .name = running_name });
    try fixture.executable_write(&.{ .content = content_old, .name = staged_name });

    var running: [program_module.executable_bytes_max]u8 = undefined;
    var staged: [program_module.executable_bytes_max]u8 = undefined;
    var old: [program_module.executable_bytes_max]u8 = undefined;

    const running_path = try fixture.path_of(running_name, &running);
    const staged_path = try fixture.path_of(staged_name, &staged);
    const path_old = try std.mem.print(&old, "{s}.old", .{running_path});

    var child = try std.process.spawn(testing.io, .{ .argv = &.{ running_path, "sleep" } });
    defer child.kill(testing.io);

    const paths: platform.Install = .{
        .executable = running_path,
        .old = path_old,
        .staged = staged_path,
    };

    try platform.Native.install(testing.io, &paths);
    try fixture.content_expect(&.{ .content = content_old, .name = running_name });

    const staged_access = fixture.directory.access(testing.io, staged_name, access_options);

    try testing.expectError(error.FileNotFound, staged_access);
}

test "relaunch replaces the process with the program" {
    const relaunch_name = "relaunch" ++ suffix;

    var fixture: Fixture = undefined;

    try fixture.init(&.{ .content = "placeholder", .name = relaunch_name });
    defer fixture.deinit();

    try fixture.executable_write(&.{ .content = fixture.helper, .name = relaunch_name });

    var program: [program_module.executable_bytes_max]u8 = undefined;
    var marker: [program_module.executable_bytes_max]u8 = undefined;

    const program_path = try fixture.path_of(relaunch_name, &program);
    const directory_path = std.Io.Dir.path.dirname(program_path) orelse unreachable;
    const marker_path = try std.mem.print(&marker, "{s}{s}marker", .{
        directory_path,
        std.Io.Dir.path.sep_str,
    });

    const argv = [_][]const u8{ program_path, "relaunch", marker_path };

    var child = try std.process.spawn(testing.io, .{ .argv = &argv });
    const term = try child.wait(testing.io);

    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, term);
    try fixture.marker_wait();
}
