//! A program run once, from its first statement to its last.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("wamr");
const wamr = @import("wamr.zig");
const env = @import("env.zig");
const castle = @import("castle");
const gom_host = @import("gom_host.zig");
const gom4z = @import("gom4z");
const calls = @import("calls.zig");
const Writer = std.Io.Writer;

pub const Error = Allocator.Error || Writer.Error || error{NoEngine};

/// WAMR's own, beside the one in memory.
const stack = 4 * 1024 * 1024;

/// A program that has run its statements, and whose functions and classes
/// marked `@reflect` are there to be used until it is ended. Beside asc's `env`
/// (`env.zig`) and "gom" (`gom_host.zig`) it has the functions that the
/// caller has registered with WAMR (`start` first).
pub const Running = struct {
    gpa: Allocator,
    bytes: []u8,
    module: c.wasm_module_t = null,
    inst: c.wasm_module_inst_t = null,
    env: c.wasm_exec_env_t = null,
    call: env.Call,
    outer: *env.Call,
    world: gom_host.World = undefined,
    gom: gom_host.Gom = undefined,
    /// `world` and `gom` are.
    made: bool = false,
    outer_gom: ?*gom_host.Gom,
    /// What its module says of its functions' units.
    types: calls.Types = .{},
    /// `types`, and names of functions looked for.
    arena: std.heap.ArenaAllocator,

    /// Runs what `compile` made, writing to `out`; null: it stopped, and
    /// why is told there.
    pub fn start(gpa: Allocator, io: std.Io, wasm: []const u8, of: castle.Description, out: *Writer) Error!?*Running {
        return startWith(gpa, io, wasm, of, &.{}, out);
    }

    /// `given`: the caller's functions, by which those the program imports
    /// are checked: it is not run where they differ in a unit.
    pub fn startWith(gpa: Allocator, io: std.Io, wasm: []const u8, of: castle.Description, given: []const calls.Given, out: *Writer) Error!?*Running {
        if (!wamr.start()) return error.NoEngine;
        if (!env.register() or !gom_host.register()) return error.NoEngine;
        const r = try gpa.create(Running);
        // WAMR keeps the bytes, and writes in them.
        r.* = .{ .gpa = gpa, .bytes = &.{}, .call = .{ .io = io, .out = out }, .outer = env.current, .outer_gom = gom_host.current, .arena = .init(gpa) };
        env.current = &r.call;
        errdefer r.end();
        r.bytes = try gpa.dupe(u8, wasm);
        r.world.init(gpa);
        r.gom.init(gpa, &r.world.cx, of) catch |e| {
            r.world.deinit();
            return if (e == error.OutOfMemory) error.OutOfMemory else error.NoEngine;
        };
        r.made = true;
        gom_host.current = &r.gom;
        var why: [160]u8 = undefined;
        r.module = c.wasm_runtime_load(r.bytes.ptr, @intCast(r.bytes.len), &why, why.len) orelse {
            try out.print("Not run: {s}\n", .{std.mem.sliceTo(&why, 0)});
            r.end();
            return null;
        };
        r.types = calls.Types.of(r.arena.allocator(), r.module) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            try out.print("Not run: its functions' units are not known ({t})\n", .{e});
            r.end();
            return null;
        };
        if (r.types.refused(given)) |x| {
            try out.print("Not run: it takes {s}.{s} to be {f}, and it is {f}\n", .{ x.wanted.module, x.wanted.name, x.wanted.signature, x.given });
            r.end();
            return null;
        }
        // The statements are the module's start: an instance has run them.
        r.world.cx.txns.begin();
        r.inst = c.wasm_runtime_instantiate(r.module, stack, 0, &why, why.len);
        r.world.cx.txns.end();
        if (r.call.failed) return error.WriteFailed;
        if (r.inst == null) {
            if (!r.call.aborted) try env.stopped(std.mem.sliceTo(&why, 0), out);
            r.end();
            return null;
        }
        r.env = c.wasm_runtime_create_exec_env(r.inst, stack) orelse return error.NoEngine;
        r.gom.env = r.env;
        return r;
    }

    /// The function it exports as `name`; `args`: of several versions, the
    /// one that takes just these units. Kept until it is ended.
    pub fn function(r: *Running, name: []const u8, args: []const gom4z.units.Unit) calls.Error!calls.Function {
        return calls.function(r, name, args);
    }
    /// The same, as `F`: `fn (Mm, Mm) Mm2`, of `gom4z.units.Number`s.
    /// Nothing is checked when it is called.
    pub fn typed(r: *Running, comptime F: type, name: []const u8) calls.Error!calls.Typed(F) {
        return calls.typed(r, F, name);
    }

    /// What its memory holds at `address`; null: that is outside it.
    pub fn word(r: *Running, address: u32) ?u32 {
        if (!c.wasm_runtime_validate_app_addr(r.inst, address, 4)) return null;
        const at: *align(1) const u32 = @ptrCast(c.wasm_runtime_addr_app_to_native(r.inst, address) orelse return null);
        return at.*;
    }

    /// Tells why a call into the program did not end, and lets it go on.
    pub fn stopped(r: *Running) Writer.Error!void {
        if (c.wasm_runtime_get_exception(r.inst)) |why| if (!r.call.aborted) try env.stopped(std.mem.span(why), r.call.out);
        r.call.aborted = false;
        c.wasm_runtime_clear_exception(r.inst);
    }

    pub fn end(r: *Running) void {
        if (r.made) {
            r.gom.deinit();
            r.world.deinit();
        }
        if (r.env != null) c.wasm_runtime_destroy_exec_env(r.env);
        if (r.inst != null) c.wasm_runtime_deinstantiate(r.inst);
        if (r.module != null) c.wasm_runtime_unload(r.module);
        r.arena.deinit();
        r.gpa.free(r.bytes);
        env.current = r.outer;
        gom_host.current = r.outer_gom;
        gom_host.unregister();
        env.unregister();
        c.wasm_runtime_destroy();
        r.gpa.destroy(r);
    }
};

/// Runs the statements of a module `compile` made, which write to `out`.
/// Whether they all did; if not, why is told there.
pub fn run(gpa: Allocator, io: std.Io, wasm: []const u8, of: castle.Description, out: *Writer) Error!bool {
    const r = try Running.start(gpa, io, wasm, of, out) orelse return false;
    r.end();
    return true;
}

test run {
    const gpa = std.testing.allocator;
    for ([_]struct { []const u8, bool, []const u8 }{
        .{ "let s = 0; for (let i = 0; i < 4; i++) s += i; console.log(s.toString());", true, "6\n" },
        .{ "console.log(\"a\"); throw new Error(\"no\"); console.log(\"b\");", false, "a\nStopped: no (main.ts, line 1, column 19)\n" },
        .{ "let a = 0; console.log((1 / a).toString());", false, "Stopped: integer divide by zero\n" },
    }) |t| {
        var made = try castle.compile(gpa, t[0], .{});
        defer made.deinit();
        var out: Writer.Allocating = .init(gpa);
        defer out.deinit();
        const fine = try run(gpa, std.testing.io, made.wasm.?, made.gom, &out.writer);
        try std.testing.expectEqualStrings(t[2], out.written());
        try std.testing.expectEqual(t[1], fine);
    }
}
