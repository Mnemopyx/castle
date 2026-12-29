const std = @import("std");

/// Castle: an AssemblyScript compiler, what runs its Wasm, and the `castle`
/// command. The modules a program may take:
///
/// - `castle`: AssemblyScript (or a tree of your own) in, Wasm out;
/// - `castle_wamr`: runs it, a statement at a time too (WAMR);
/// - `assemblyscript`: the parser;
/// - `line`: a line edited at a terminal, and its history;
/// - `wamr`: WAMR's own interface (wasm_export.h).
///
/// Artifacts: `castle`, and `castle-compile`, which has no WAMR in it.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const fast_deps = b.option(bool, "fast-deps", "Build WAMR for speed whatever the rest is built for (default: true)") orelse true;
    const dep_optimize: std.builtin.OptimizeMode = if (fast_deps) .ReleaseFast else optimize;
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

    // What needs WAMR, fetched on first use.
    const wamr = wamrModule(b, target, optimize, dep_optimize) orelse return;
    b.modules.put(b.allocator, "wamr", wamr) catch @panic("OOM");
    const castle_wamr = b.addModule("castle_wamr", .{
        .root_source_file = b.path("src/castle/wamr.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "wamr", .module = wamr },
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
            .{ .name = "castle_wamr", .module = castle_wamr },
            .{ .name = "castle", .module = castle },
            .{ .name = "line", .module = line },
        },
    });
    b.installArtifact(b.addExecutable(.{ .name = "castle", .root_module = app }));
    for ([_]*std.Build.Module{ castle_wamr, app }) |m|
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = m, .filters = filters })).step);
}

/// WAMR (WebAssembly Micro Runtime) built from its sources with zig cc and
/// zig c++, as its CMake would with WAMR_BUILD_FAST_JIT=1, the classic
/// interpreter beside it, no WASI and no libc-builtin (a host gives its
/// programs what they may call). Fast JIT exists only for x86-64; another
/// target gets the classic interpreter alone. Returns its API
/// (wasm_export.h) as a module linking the library, or null while the
/// lazy packages are being fetched.
fn wamrModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, dep_optimize: std.builtin.OptimizeMode) ?*std.Build.Module {
    const wamr_dep = b.lazyDependency("wamr", .{}) orelse return null;
    const t = target.result;
    const x64 = t.cpu.arch == .x86_64;
    const windows = t.os.tag == .windows;
    const jit = x64 and (windows or t.os.tag == .linux);
    const asmjit_dep: ?*std.Build.Dependency = if (jit) (b.lazyDependency("asmjit", .{}) orelse return null) else null;
    const w = wamr_dep.path("");
    const lib = b.addLibrary(.{
        .name = "wamr",
        .linkage = .static,
        .root_module = b.createModule(.{ .target = target, .optimize = dep_optimize, .link_libc = true, .link_libcpp = jit or windows }),
    });
    const m = lib.root_module;
    // UBSan traps on WAMR's deliberate unaligned reads (LEB128, bytecode).
    m.sanitize_c = .off;
    const plat = if (windows) "windows" else if (t.os.tag == .macos) "darwin" else "linux";
    const incs = [_][]const u8{
        "core/iwasm/interpreter",       "core/iwasm/include",  "core/iwasm/common",
        "core/shared/mem-alloc",        "core/shared/utils",   "core/shared/utils/uncommon",
        "core/shared/platform/include", "core/iwasm/fast-jit",
        "core/iwasm/libraries/thread-mgr",
    };
    for (incs) |i| m.addIncludePath(wamr_dep.path(i));
    m.addIncludePath(wamr_dep.path(b.fmt("core/shared/platform/{s}", .{plat})));
    if (t.os.tag == .macos) {
        // Included there, never used; not among the macOS headers Zig has.
        const missing = b.addWriteFiles();
        _ = missing.add("sys/timeb.h", "");
        m.addIncludePath(missing.getDirectory());
    }
    const defs = [_][2][]const u8{
        .{ "BH_MALLOC", "wasm_runtime_malloc" }, .{ "BH_FREE", "wasm_runtime_free" },
        .{ "WASM_ENABLE_INTERP", "1" },          .{ "WASM_ENABLE_FAST_INTERP", "0" },
        .{ "WASM_ENABLE_AOT", "0" },             .{ "WASM_ENABLE_LIBC_BUILTIN", "0" },
        .{ "WASM_ENABLE_LIBC_WASI", "0" },       .{ "WASM_ENABLE_BULK_MEMORY", "1" },
        .{ "WASM_ENABLE_REF_TYPES", "1" },       .{ "WASM_ENABLE_SIMD", "0" },
        .{ "WASM_ENABLE_SHARED_MEMORY", "1" },   .{ "WASM_ENABLE_MULTI_MODULE", "0" },
        .{ "WASM_ENABLE_MINI_LOADER", "0" },     .{ "WASM_ENABLE_SHRUNK_MEMORY", "1" },
        .{ "WASM_ENABLE_LOAD_CUSTOM_SECTION", "1" },
        .{ "WASM_GLOBAL_HEAP_SIZE", "0" },
        // Loops look at whether they are to stop (`wamr.stop`), in both modes.
        .{ "WASM_ENABLE_THREAD_MGR", "1" },
    };
    for (defs) |d| m.addCMacro(d[0], d[1]);
    // Unasked, WAMR takes 64-bit atomics from zig cc to be lacking, and
    // growing a shared memory then waits for ever for a lock it holds.
    m.addCMacro("WASM_UINT64_IS_ATOMIC", "1");
    // Bounds checked by guard pages and signals; on Windows that is MSVC's
    // __try, which MinGW lacks, so there the checks are in code.
    const hw = if (windows) "1" else "0";
    m.addCMacro("WASM_DISABLE_HW_BOUND_CHECK", hw);
    m.addCMacro("WASM_DISABLE_STACK_HW_BOUND_CHECK", hw);
    // The Fast JIT compiles on threads of its own. WAMR's 128 KiB stack
    // for them is too small in a large program: glibc counts the static TLS
    // in a thread's stack and refuses with EINVAL.
    m.addCMacro("APP_THREAD_STACK_SIZE_DEFAULT", "(4 * 1024 * 1024)");
    m.addCMacro("APP_THREAD_STACK_SIZE_MIN", "(256 * 1024)");
    if (jit) {
        m.addCMacro("WASM_ENABLE_FAST_JIT", "1");
        m.addCMacro("WASM_ENABLE_LAZY_JIT", "1");
    }
    m.addCMacro(if (x64) "BUILD_TARGET_X86_64" else if (t.cpu.arch == .aarch64) "BUILD_TARGET_AARCH64" else "BUILD_TARGET_GENERAL", "");
    if (windows) {
        m.addCMacro("BH_PLATFORM_WINDOWS", "");
        m.addCMacro("HAVE_STRUCT_TIMESPEC", "");
        m.addCMacro("_WINSOCK_DEPRECATED_NO_WARNINGS", "");
        m.linkSystemLibrary("ws2_32", .{});
    } else {
        m.addCMacro(if (t.os.tag == .macos) "BH_PLATFORM_DARWIN" else "BH_PLATFORM_LINUX", "");
        m.addCMacro("_GNU_SOURCE", "");
        if (t.os.tag == .linux) m.addCMacro("WASM_HAVE_MREMAP", "1");
    }
    const cflags: []const []const u8 = &.{ "-std=gnu99", "-fno-sanitize=undefined", "-Wno-everything" };
    m.addCSourceFiles(.{ .root = w, .flags = cflags, .files = &.{
        "core/shared/mem-alloc/ems/ems_alloc.c",        "core/shared/mem-alloc/ems/ems_gc.c",
        "core/shared/mem-alloc/ems/ems_hmu.c",          "core/shared/mem-alloc/ems/ems_kfc.c",
        "core/shared/mem-alloc/mem_alloc.c",            "core/shared/utils/bh_assert.c",
        "core/shared/utils/bh_bitmap.c",                "core/shared/utils/bh_common.c",
        "core/shared/utils/bh_hashmap.c",               "core/shared/utils/bh_leb128.c",
        "core/shared/utils/bh_list.c",                  "core/shared/utils/bh_log.c",
        "core/shared/utils/bh_queue.c",                 "core/shared/utils/bh_vector.c",
        "core/shared/utils/runtime_timer.c",            "core/iwasm/common/wasm_application.c",
        "core/iwasm/common/wasm_blocking_op.c",         "core/iwasm/common/wasm_c_api.c",
        "core/iwasm/common/wasm_exec_env.c",            "core/iwasm/common/wasm_loader_common.c",
        "core/iwasm/common/wasm_memory.c",              "core/iwasm/common/wasm_native.c",
        "core/iwasm/common/wasm_runtime_common.c",      "core/iwasm/common/wasm_shared_memory.c",
        "core/iwasm/interpreter/wasm_interp_classic.c", "core/iwasm/interpreter/wasm_loader.c",
        "core/iwasm/interpreter/wasm_runtime.c",        "core/iwasm/libraries/thread-mgr/thread_manager.c",
    } });
    if (windows) {
        m.addCSourceFiles(.{ .root = w, .flags = cflags, .files = &.{
            "core/shared/platform/windows/platform_init.c", "core/shared/platform/windows/win_clock.c",
            "core/shared/platform/windows/win_malloc.c",    "core/shared/platform/windows/win_memmap.c",
            "core/shared/platform/windows/win_socket.c",    "core/shared/platform/windows/win_thread.c",
            "core/shared/platform/windows/win_time.c",      "core/shared/platform/windows/win_util.c",
            "core/shared/platform/common/memory/mremap.c",
        } });
        m.addCSourceFiles(.{ .root = w, .flags = &.{"-std=c++17"}, .files = &.{"core/shared/platform/windows/win_atomic.cpp"} });
    } else {
        m.addCSourceFiles(.{ .root = w, .flags = cflags, .files = &.{
            b.fmt("core/shared/platform/{s}/platform_init.c", .{plat}),
            "core/shared/platform/common/posix/posix_blocking_op.c",
            "core/shared/platform/common/posix/posix_malloc.c",
            "core/shared/platform/common/posix/posix_memmap.c",
            "core/shared/platform/common/posix/posix_sleep.c",
            "core/shared/platform/common/posix/posix_thread.c",
            "core/shared/platform/common/posix/posix_time.c",
        } });
    }
    // The call into a host function: per ABI, in assembly where WAMR has it.
    if (x64) {
        m.addAssemblyFile(wamr_dep.path(if (windows) "core/iwasm/common/arch/invokeNative_mingw_x64.s" else "core/iwasm/common/arch/invokeNative_em64.s"));
    } else if (t.cpu.arch == .aarch64) {
        m.addAssemblyFile(wamr_dep.path("core/iwasm/common/arch/invokeNative_aarch64.s"));
    } else {
        m.addCSourceFiles(.{ .root = w, .flags = cflags, .files = &.{"core/iwasm/common/arch/invokeNative_general.c"} });
    }
    if (asmjit_dep) |a| {
        const aj = [_][]const u8{
            "ASMJIT_STATIC",     "ASMJIT_NO_DEPRECATED", "ASMJIT_NO_BUILDER",    "ASMJIT_NO_COMPILER",      "ASMJIT_NO_JIT",
            "ASMJIT_NO_LOGGING", "ASMJIT_NO_TEXT",       "ASMJIT_NO_VALIDATION", "ASMJIT_NO_INTROSPECTION", "ASMJIT_NO_INTRINSICS",
            "ASMJIT_NO_AARCH64", "ASMJIT_NO_AARCH32",
        };
        for (aj) |d| m.addCMacro(d, "");
        m.addIncludePath(a.path("src"));
        m.addCSourceFiles(.{ .root = w, .flags = cflags, .files = &.{
            "core/iwasm/fast-jit/fe/jit_emit_compare.c",    "core/iwasm/fast-jit/fe/jit_emit_const.c",
            "core/iwasm/fast-jit/fe/jit_emit_control.c",    "core/iwasm/fast-jit/fe/jit_emit_conversion.c",
            "core/iwasm/fast-jit/fe/jit_emit_exception.c",  "core/iwasm/fast-jit/fe/jit_emit_function.c",
            "core/iwasm/fast-jit/fe/jit_emit_memory.c",     "core/iwasm/fast-jit/fe/jit_emit_numberic.c",
            "core/iwasm/fast-jit/fe/jit_emit_parametric.c", "core/iwasm/fast-jit/fe/jit_emit_table.c",
            "core/iwasm/fast-jit/fe/jit_emit_variable.c",   "core/iwasm/fast-jit/jit_codecache.c",
            "core/iwasm/fast-jit/jit_codegen.c",            "core/iwasm/fast-jit/jit_compiler.c",
            "core/iwasm/fast-jit/jit_dump.c",               "core/iwasm/fast-jit/jit_frontend.c",
            "core/iwasm/fast-jit/jit_ir.c",                 "core/iwasm/fast-jit/jit_regalloc.c",
        } });
        const cxx: []const []const u8 = &.{ "-std=c++17", "-fno-sanitize=undefined", "-Wno-everything" };
        m.addCSourceFiles(.{ .root = w, .flags = cxx, .files = &.{"core/iwasm/fast-jit/cg/x86-64/jit_codegen_x86_64.cpp"} });
        m.addCSourceFiles(.{ .root = a.path("src/asmjit"), .flags = cxx, .files = &.{
            "core/archtraits.cpp",   "core/assembler.cpp",   "core/builder.cpp",      "core/codeholder.cpp",
            "core/codewriter.cpp",   "core/compiler.cpp",    "core/constpool.cpp",    "core/cpuinfo.cpp",
            "core/emithelper.cpp",   "core/emitter.cpp",     "core/emitterutils.cpp", "core/environment.cpp",
            "core/errorhandler.cpp", "core/formatter.cpp",   "core/func.cpp",         "core/funcargscontext.cpp",
            "core/globals.cpp",      "core/inst.cpp",        "core/jitallocator.cpp", "core/jitruntime.cpp",
            "core/logger.cpp",       "core/operand.cpp",     "core/osutils.cpp",      "core/ralocal.cpp",
            "core/rapass.cpp",       "core/rastack.cpp",     "core/string.cpp",       "core/support.cpp",
            "core/target.cpp",       "core/type.cpp",        "core/virtmem.cpp",      "core/zone.cpp",
            "core/zonehash.cpp",     "core/zonelist.cpp",    "core/zonestack.cpp",    "core/zonetree.cpp",
            "core/zonevector.cpp",   "x86/x86assembler.cpp", "x86/x86builder.cpp",    "x86/x86compiler.cpp",
            "x86/x86emithelper.cpp", "x86/x86formatter.cpp", "x86/x86func.cpp",       "x86/x86instapi.cpp",
            "x86/x86instdb.cpp",     "x86/x86operand.cpp",   "x86/x86rapass.cpp",
        } });
    }
    // Its embedding API as a Zig module (Zig 0.17 has no @cImport).
    const api = b.addTranslateC(.{ .root_source_file = wamr_dep.path("core/iwasm/include/wasm_export.h"), .target = target, .optimize = optimize, .link_libc = true });
    const mod = api.createModule();
    mod.linkLibrary(lib);
    return mod;
}
