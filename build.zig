const std = @import("std");

const assert = std.debug.assert;

const Artifact = struct {
    name: []const u8,
    root: []const u8,
};

const Context = struct {
    bounded: *std.Build.Module,
    builder: *std.Build,
    filters: []const []const u8,
    optimize: std.lang.Optimize,
    reincarnation: *std.Build.Module,
    steps: Steps,
    target: std.Build.ResolvedTarget,
};

const Steps = struct {
    check: *std.Build.Step,
    continuous_integration: *std.Build.Step,
    example: *std.Build.Step,
    fuzz: *std.Build.Step,
    fuzz_build: *std.Build.Step,
    fuzz_smoke: *std.Build.Step,
    test_all: *std.Build.Step,
    test_format: *std.Build.Step,
    test_network: *std.Build.Step,
    test_unit: *std.Build.Step,
};

const artifact_example: Artifact = .{ .name = "update", .root = "examples/update.zig" };
const artifact_fuzz: Artifact = .{ .name = "fuzz", .root = "src/fuzz_tests.zig" };
const artifact_helper: Artifact = .{ .name = "helper", .root = "src/testing/helper.zig" };
const dependency_options: struct {} = .{};
const format_paths = [_][]const u8{ "build.zig", "examples", "src" };
const helper_version = "1.1.0";
const module_root = "src/reincarnation.zig";
const network_tests_root = "src/network_tests.zig";
const unit_tests_root = "src/unit_tests.zig";

const install_options: std.Build.Step.InstallArtifact.Options = .{
    .dest_dir = .default,
    .pdb_dir = .default,
    .compiler_rt_dyn_lib_dir = .default,
    .h_dir = .default,
    .implib_dir = .default,
    .dylib_symlinks = null,
    .dest_sub_path = null,
};

const supported_targets = [_]std.Target.Query{
    .{ .cpu_arch = .x86_64, .os_tag = .linux },
    .{ .cpu_arch = .x86_64, .os_tag = .windows },
};

comptime {
    assert(format_paths.len == 3);
    assert(supported_targets.len == 2);
}

pub fn build(builder: *std.Build) void {
    assert(builder.graph.host.result.ptrBitWidth() == 64);

    const filters = builder.option(
        []const []const u8,
        "test-filter",
        "Skip tests that do not match any filter",
    ) orelse &.{};

    const bounded = builder.dependency("bounded", dependency_options).module("bounded");

    const reincarnation = builder.addModule("reincarnation", .{
        .root_source_file = builder.path(module_root),
        .imports = &.{.{ .name = "bounded", .module = bounded }},
    });

    const context = Context{
        .bounded = bounded,
        .builder = builder,
        .filters = filters,
        .optimize = builder.standardOptimizeOption(.{ .preferred_optimize_mode = null }),
        .reincarnation = reincarnation,
        .steps = steps_declare(builder),
        .target = builder.standardTargetOptions(.{ .whitelist = null, .default_target = .{} }),
    };

    add_check(&context);
    add_example(&context);
    add_format(&context);
    add_fuzz(&context);
    add_network_tests(&context);
    add_unit_tests(&context);

    context.steps.continuous_integration.dependOn(context.steps.check);
    context.steps.continuous_integration.dependOn(context.steps.fuzz_smoke);
    context.steps.continuous_integration.dependOn(context.steps.test_all);
}

fn steps_declare(builder: *std.Build) Steps {
    assert(builder.graph.host.result.ptrBitWidth() == 64);

    const result = Steps{
        .check = builder.step("check", "Compile every artifact for Linux and Windows"),
        .continuous_integration = builder.step("ci", "Run every check, test, and fuzz smoke"),
        .example = builder.step("example", "Build the example program"),
        .fuzz = builder.step("fuzz", "Run a fuzzer: zig build fuzz -- <fuzzer> [seed]"),
        .fuzz_build = builder.step("fuzz:build", "Compile the fuzzers without running them"),
        .fuzz_smoke = builder.step("fuzz:smoke", "Run every fuzzer briefly with a fixed seed"),
        .test_all = builder.step("test", "Run every test suite and the format check"),
        .test_format = builder.step("test:fmt", "Check that every source file is formatted"),
        .test_network = builder.step("test:network", "Fetch real GitHub releases over the network"),
        .test_unit = builder.step("test:unit", "Run the unit tests and the tidy check"),
    };

    assert(result.check != result.test_all);
    assert(result.test_network != result.test_all);

    return result;
}

fn executable(
    context: *const Context,
    target: std.Build.ResolvedTarget,
    artifact: *const Artifact,
    imports: []const std.Build.Module.Import,
) *std.Build.Step.Compile {
    assert(target.result.ptrBitWidth() == 64);
    assert(artifact.name.len > 0);
    assert(std.mem.endsWith(u8, artifact.root, ".zig"));
    assert(imports.len > 0);

    return context.builder.addExecutable(.{
        .name = artifact.name,
        .root_module = context.builder.createModule(.{
            .root_source_file = context.builder.path(artifact.root),
            .target = target,
            .optimize = context.optimize,
            .imports = imports,
        }),
    });
}

fn helper_manifest(context: *const Context, target: std.Build.ResolvedTarget) *std.Build.Module {
    assert(target.result.ptrBitWidth() == 64);
    assert(helper_version.len > 0);

    const version = context.builder.addOptions();

    version.addOption([]const u8, "helper_version", helper_version);

    const helper = executable(context, target, &artifact_helper, &.{
        .{ .name = "manifest", .module = version.createModule() },
        .{ .name = "reincarnation", .module = context.reincarnation },
    });

    const manifest = context.builder.addOptions();

    manifest.addOption([]const u8, "helper_version", helper_version);
    manifest.addOptionPath("helper_path", helper.getEmittedBin());

    return manifest.createModule();
}

fn unit_tests(context: *const Context, target: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    assert(target.result.ptrBitWidth() == 64);
    assert(context.filters.len < 64);

    return context.builder.addTest(.{
        .name = "unit_tests",
        .root_module = context.builder.createModule(.{
            .root_source_file = context.builder.path(unit_tests_root),
            .target = target,
            .optimize = context.optimize,
            .imports = &.{
                .{ .name = "bounded", .module = context.bounded },
                .{ .name = "manifest", .module = helper_manifest(context, target) },
            },
        }),
        .filters = context.filters,
    });
}

fn add_check(context: *const Context) void {
    assert(supported_targets.len > 0);
    assert(context.steps.check != context.steps.test_all);

    const bounded: std.Build.Module.Import = .{ .name = "bounded", .module = context.bounded };

    const reincarnation: std.Build.Module.Import = .{
        .name = "reincarnation",
        .module = context.reincarnation,
    };

    for (supported_targets) |query| {
        const resolved = context.builder.resolveTargetQuery(query);
        const example = executable(context, resolved, &artifact_example, &.{reincarnation});
        const fuzz = executable(context, resolved, &artifact_fuzz, &.{bounded});

        context.steps.check.dependOn(&example.step);
        context.steps.check.dependOn(&fuzz.step);
        context.steps.check.dependOn(&unit_tests(context, resolved).step);
    }
}

fn add_example(context: *const Context) void {
    assert(context.steps.example != context.steps.check);
    assert(artifact_example.root.len > 0);

    const example = executable(context, context.target, &artifact_example, &.{
        .{ .name = "reincarnation", .module = context.reincarnation },
    });

    const install = context.builder.addInstallArtifact(example, install_options);

    context.steps.example.dependOn(&install.step);
}

fn add_format(context: *const Context) void {
    assert(format_paths.len > 0);
    assert(context.steps.test_format != context.steps.test_all);

    const format = context.builder.addFmt(.{
        .paths = context.builder.pathList(&format_paths),
        .check = true,
    });

    context.steps.test_format.dependOn(&format.step);
    context.steps.test_all.dependOn(&format.step);
}

fn add_fuzz(context: *const Context) void {
    assert(context.steps.fuzz != context.steps.fuzz_smoke);
    assert(artifact_fuzz.root.len > 0);

    const fuzz = executable(context, context.target, &artifact_fuzz, &.{
        .{ .name = "bounded", .module = context.bounded },
    });

    const fuzz_run = context.builder.addRunArtifact(fuzz);
    const fuzz_smoke = context.builder.addRunArtifact(fuzz);
    const fuzz_install = context.builder.addInstallArtifact(fuzz, install_options);

    fuzz_run.addPassthruArgs();
    fuzz_smoke.addArg("smoke");

    context.steps.fuzz.dependOn(&fuzz_run.step);
    context.steps.fuzz_build.dependOn(&fuzz_install.step);
    context.steps.fuzz_smoke.dependOn(&fuzz_smoke.step);
}

fn add_network_tests(context: *const Context) void {
    assert(context.steps.test_network != context.steps.test_all);
    assert(network_tests_root.len > 0);

    const suite = context.builder.addTest(.{
        .name = "network_tests",
        .root_module = context.builder.createModule(.{
            .root_source_file = context.builder.path(network_tests_root),
            .target = context.target,
            .optimize = context.optimize,
            .imports = &.{.{ .name = "bounded", .module = context.bounded }},
        }),
        .filters = context.filters,
    });

    const run = context.builder.addRunArtifact(suite);

    run.has_side_effects = true;

    context.steps.test_network.dependOn(&run.step);
    context.steps.check.dependOn(&suite.step);
}

fn add_unit_tests(context: *const Context) void {
    assert(context.steps.test_unit != context.steps.test_all);
    assert(unit_tests_root.len > 0);

    const suite = unit_tests(context, context.target);
    const run = context.builder.addRunArtifact(suite);

    run.setCwd(context.builder.path("."));
    run.has_side_effects = true;

    context.steps.test_unit.dependOn(&run.step);
    context.steps.test_all.dependOn(&run.step);
}
