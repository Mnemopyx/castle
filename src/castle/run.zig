//! A program run once, from its first statement to its last.

const std = @import("std");
const Allocator = std.mem.Allocator;
const wasmtime = @import("wasmtime.zig");
const Linker = wasmtime.Linker;
const Store = wasmtime.Store;
const env = @import("env.zig");
const castle = @import("castle");
const gom_host = @import("gom_host.zig");
const gom4z = @import("gom4z");
const calls = @import("calls.zig");
const Writer = std.Io.Writer;

pub const Error = Allocator.Error || Writer.Error || error{NoEngine};

/// What the caller has for a program, beside asc's `env` (`env.zig`) and
/// "gom" (`gom_host.zig`).
pub const Options = struct {
    /// Its functions, which the program imports.
    natives: []const wasmtime.Natives = &.{},
    /// By which those the program imports are checked: it is not run where
    /// they differ in a unit.
    given: []const calls.Given = &.{},
    /// Where its classes and objects are to be, with other programs': each
    /// has the type information of those before it, by the same numbers.
    /// Null: a world of its own. It is one thread's at a time, starting and
    /// running, and no two programs in it may have a class of one file and
    /// name.
    world: ?*gom_host.World = null,
};

/// A program that has run its statements, and whose functions and classes
/// marked `@reflect` are there to be used until it is ended.
pub const Running = struct {
    gpa: Allocator,
    linker: ?*Linker = null,
    store: ?*Store = null,
    call: env.Call,
    outer: *env.Call,
    /// Its own; `null`: it is another's.
    own: ?gom_host.World = null,
    world: *gom_host.World = undefined,
    gom: gom_host.Gom = undefined,
    /// `gom` is.
    made: bool = false,
    outer_gom: ?*gom_host.Gom,
    /// What its module says of its functions' units.
    types: calls.Types = .{},
    /// `types`, and names of functions looked for.
    arena: std.heap.ArenaAllocator,

    /// Runs what `compile` made, writing to `out`; null: it stopped, and
    /// why is told there.
    pub fn start(gpa: Allocator, io: std.Io, wasm: []const u8, of: castle.Description, options: Options, out: *Writer) Error!?*Running {
        const r = try gpa.create(Running);
        r.* = .{ .gpa = gpa, .call = .{ .io = io, .out = out }, .outer = env.current, .outer_gom = gom_host.current, .arena = .init(gpa) };
        env.current = &r.call;
        errdefer r.end();
        const world = options.world orelse blk: {
            r.own = .{};
            r.own.?.init(gpa);
            break :blk &r.own.?;
        };
        r.world = world;
        r.gom.init(gpa, &world.cx, of) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.NoEngine;
        r.made = true;
        // Whether it reads type information.
        var imports: wasmtime.Imports = .of(wasm);
        const asks = while (imports.next()) |x| {
            if (std.mem.eql(u8, x.module, castle.types_memory[0]) and std.mem.eql(u8, x.name, castle.types_memory[1])) break true;
        } else false;
        const compiler: wasmtime.Compiler = if (asks) .types else .fast;
        if (asks) {
            if (world.types == null) world.types = try .init();
            r.gom.tell(&world.types.?, of) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.NoEngine;
        }
        gom_host.current = &r.gom;
        r.linker = try .init(gpa, compiler, &.{ env.natives, gom_host.natives });
        for (options.natives) |n| try r.linker.?.add(n);
        r.types = calls.Types.of(r.arena.allocator(), wasm) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            try out.print("Not run: its functions' units are not known ({t})\n", .{e});
            r.end();
            return null;
        };
        if (r.types.refused(options.given)) |x| {
            try out.print("Not run: it takes {s}.{s} to be {f}, and it is {f}\n", .{ x.wanted.module, x.wanted.name, x.wanted.signature, x.given });
            r.end();
            return null;
        }
        var why: wasmtime.Why = .{};
        const module = wasmtime.Module.load(wasm, compiler, &why) orelse {
            try out.print("Not run: {s}\n", .{why.told()});
            r.end();
            return null;
        };
        defer module.deinit();
        const x: *Store = try .init(gpa, r.linker.?);
        r.store = x;
        r.gom.store = x;
        // The statements are the module's start: an instance has run them.
        if (asks) try x.provideTypes(&world.types.?);
        world.cx.txns.begin();
        const fine = x.instantiate(module);
        world.cx.txns.end();
        if (r.call.failed) return error.WriteFailed;
        if (!fine) {
            if (!r.call.aborted) try env.stopped(x.why(), out);
            r.end();
            return null;
        }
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
        return std.mem.readInt(u32, (r.store.?.at(address, 4) orelse return null)[0..4], .little);
    }

    /// Tells why a call into the program did not end, and lets it go on.
    pub fn stopped(r: *Running) Writer.Error!void {
        const x = r.store.?;
        if (x.why().len > 0 and !r.call.aborted) try env.stopped(x.why(), r.call.out);
        r.call.aborted = false;
        x.clear();
    }

    pub fn end(r: *Running) void {
        if (r.made) {
            r.gom.deinit();
        }
        if (r.own) |*w| w.deinit();
        if (r.store) |x| x.deinit();
        if (r.linker) |l| l.deinit();
        r.arena.deinit();
        env.current = r.outer;
        gom_host.current = r.outer_gom;
        r.gpa.destroy(r);
    }
};

/// Runs the statements of a module `compile` made, which write to `out`.
/// Whether they all did; if not, why is told there.
pub fn run(gpa: Allocator, io: std.Io, wasm: []const u8, of: castle.Description, options: Options, out: *Writer) Error!bool {
    const r = try Running.start(gpa, io, wasm, of, options, out) orelse return false;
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
        const fine = try run(gpa, std.testing.io, made.wasm.?, made.gom, .{}, &out.writer);
        try std.testing.expectEqualStrings(t[2], out.written());
        try std.testing.expectEqual(t[1], fine);
    }
}
