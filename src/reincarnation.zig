const std = @import("std");

const archive_module = @import("archive.zig");
const http_module = @import("http.zig");
const platform_module = @import("platform.zig");
const program_module = @import("program.zig");
const settings_module = @import("settings.zig");

pub const CapacityError = program_module.CapacityError;
pub const Diagnostic = program_module.Diagnostic;
pub const Error = program_module.Error;
pub const FetchError = http_module.FetchError;
pub const HTTP = http_module.HTTP;
pub const InitError = program_module.InitError;
pub const InstallError = platform_module.InstallError;
pub const Program = ProgramType(HTTP);
pub const ProgramType = program_module.ProgramType;
pub const RelaunchError = program_module.RelaunchError;
pub const ReleaseError = program_module.ReleaseError;
pub const Request = http_module.Request;
pub const Response = http_module.Response;
pub const Settings = settings_module.Settings;
pub const SettingsError = settings_module.SettingsError;
pub const TransportError = http_module.TransportError;
pub const UpdateError = program_module.UpdateError;

pub const probe_argument = program_module.probe_argument;

pub const limits = struct {
    pub const archive_bytes_max: u64 = program_module.archive_bytes_max;
    pub const arguments_count_max: u32 = program_module.arguments_count_max;
    pub const checksums_bytes_max: u32 = program_module.checksums_bytes_max;
    pub const entry_count_max: u32 = archive_module.entry_count_max;
    pub const executable_bytes_max: u32 = program_module.executable_bytes_max;
    pub const memory_bytes: u32 = http_module.memory_bytes;
    pub const program_bytes_max: u64 = program_module.program_bytes_max;
    pub const redirect_bytes_max: u32 = http_module.redirect_bytes_max;
    pub const update_stack_bytes: u32 = program_module.update_stack_bytes;
};

const testing = std.testing;

test {
    testing.refAllDecls(@This());
    testing.refAllDecls(Program);
    testing.refAllDecls(limits);

    const options: Program.Options = .{ .executable = null, .transport = .{} };

    var settings: Settings = .{
        .key = "00",
        .name = "demo",
        .releases = "http://example.com/releases",
        .version = "1.0.0",
    };

    const program = try testing.allocator.create(Program);
    defer testing.allocator.destroy(program);

    try testing.expectError(error.KeyInvalid, program.init(testing.io, &settings, options));

    settings.key = "98d6f1aedd8c245063acbe6402c1789ff2eaf0df98290be8c2b79db80bb56b4d";

    try testing.expectError(error.ReleasesInvalid, program.init(testing.io, &settings, options));
}
