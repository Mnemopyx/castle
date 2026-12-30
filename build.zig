const std = @import("std");

/// Castle: an AssemblyScript compiler, what runs its Wasm, and the `castle`
/// command. The modules a program may take:
///
/// - `castle`: AssemblyScript (or a tree of your own) in, Wasm out;
/// - `castle_run`: runs it, a statement at a time too, by Wasmtime;
/// - `assemblyscript`: the parser;
/// - `line`: a line edited at a terminal, and its history.
///
/// Artifacts: `castle`, and `castle-compile`, which has no Wasmtime in it.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names hold this") orelse &.{};

    const assemblyscript = b.addModule("assemblyscript", .{
        .root_source_file = b.path("src/assemblyscript/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    // Its table of units.
    const gom4z = b.dependency("gom4z", .{ .target = target, .optimize = optimize }).module("gom4z");
    const castle = b.addModule("castle", .{
        .root_source_file = b.path("src/castle/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "assemblyscript", .module = assemblyscript },
            .{ .name = "gom4z", .module = gom4z },
        },
    });
    const line = b.addModule("line", .{
        .root_source_file = b.path("src/line/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const compile = b.createModule(.{
        .root_source_file = b.path("app/compile.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "castle", .module = castle }},
    });
    b.installArtifact(b.addExecutable(.{ .name = "castle-compile", .root_module = compile }));

    const test_step = b.step("test", "Run the tests (silent: all passed)");
    for ([_]*std.Build.Module{ assemblyscript, castle, line }) |m|
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = m, .filters = filters })).step);

    // Checks over many programs (bench/).
    {
        const step = b.step("damage", "Ask the language server about broken programs (-- <times each> <seed> <file for the last one> <programs…>)");
        const run = b.addRunArtifact(b.addExecutable(.{ .name = "castle-damage", .root_module = b.createModule(.{
            .root_source_file = b.path("bench/damage.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "castle", .module = castle }},
        }) }));
        run.addPassthruArgs();
        step.dependOn(&run.step);
    }
    {
        const step = b.step("asc", "Compile the same programs with Castle and asc, and compare problems and results (-- <a built assemblyscript package> [programs] [seed]; needs node)");
        const exe = b.addExecutable(.{ .name = "castle-asc", .root_module = b.createModule(.{
            .root_source_file = b.path("bench/asc/compile.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "castle", .module = castle }},
        }) });
        const run = b.addSystemCommand(&.{"node"});
        run.addFileArg(b.path("bench/asc/compare.mjs"));
        run.addArtifactArg(exe);
        run.addPassthruArgs();
        step.dependOn(&run.step);
    }

    // What needs Wasmtime, fetched on first use.
    const wasmtime = wasmtimeModule(b, target, optimize) orelse return;
    const castle_run = b.addModule("castle_run", .{
        .root_source_file = b.path("src/castle/runner.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "wasmtime", .module = wasmtime },
            .{ .name = "castle", .module = castle },
            .{ .name = "assemblyscript", .module = assemblyscript },
            .{ .name = "gom4z", .module = gom4z },
        },
    });
    const app = b.createModule(.{
        .root_source_file = b.path("app/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "castle_run", .module = castle_run },
            .{ .name = "castle", .module = castle },
            .{ .name = "line", .module = line },
        },
    });
    b.installArtifact(b.addExecutable(.{ .name = "castle", .root_module = app }));
    for ([_]*std.Build.Module{ castle_run, app }) |m|
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = m, .filters = filters })).step);
}

/// Wasmtime's released C library, its API (wasmtime.h) as a module that
/// links it, or null while the target's package is being fetched. One that
/// no release has: null too, and a build has the compiler alone.
fn wasmtimeModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) ?*std.Build.Module {
    const t = target.result;
    const name = switch (t.os.tag) {
        .linux => switch (t.cpu.arch) {
            .x86_64 => "wasmtime_x86_64_linux",
            .aarch64 => "wasmtime_aarch64_linux",
            else => return null,
        },
        .windows => if (t.cpu.arch == .x86_64) "wasmtime_x86_64_windows" else return null,
        .macos => switch (t.cpu.arch) {
            .x86_64 => "wasmtime_x86_64_macos",
            .aarch64 => "wasmtime_aarch64_macos",
            else => return null,
        },
        else => return null,
    };
    const dep = b.lazyDependency(name, .{}) orelse return null;
    // Zig 0.17 has no @cImport.
    const api = b.addTranslateC(.{ .root_source_file = dep.path("include/wasmtime.h"), .target = target, .optimize = optimize, .link_libc = true });
    api.addIncludePath(dep.path("include"));
    const mod = api.createModule();
    if (t.os.tag == .linux and optimize == .debug) {
        // Zig's own linker, which links Debug builds here, does not read
        // Rust's archive: they find the shared library where the package is.
        mod.addObjectFile(dep.path("lib/libwasmtime.so"));
        mod.addRPath(dep.path("lib"));
        return mod;
    }
    mod.addObjectFile(dep.path("lib/libwasmtime.a"));
    mod.link_libcpp = true; // for its libunwind
    if (t.os.tag == .windows) for ([_][]const u8{ "ws2_32", "bcrypt", "advapi32", "userenv", "ntdll", "shell32", "ole32" }) |l| mod.linkSystemLibrary(l, .{});
    return mod;
}
