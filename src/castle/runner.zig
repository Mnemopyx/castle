//! What runs Castle's modules, by Wasmtime (`wasmtime.zig`): formulas
//! (`Runner`), a whole program (`run`, `Running`) and one typed a statement
//! at a time (`Prompt`).

const std = @import("std");
const castle = @import("castle");
const Engine = castle.Engine;
const Frame = castle.Frame;

/// Any Wasm, run: what a host with modules of its own takes.
pub const wasmtime = @import("wasmtime.zig");
const Store = wasmtime.Store;
const Linker = wasmtime.Linker;
pub const Prompt = @import("prompt.zig").Prompt;
pub const run = @import("run.zig").run;
pub const Running = @import("run.zig").Running;
/// Calls into a program, with units.
pub const calls = @import("calls.zig");
/// The host's half of classes marked `@reflect`.
pub const gom = @import("gom_host.zig");

/// The engine of a `castle.Library`: one thread's at a time.
pub const Runner = struct {
    state: union(enum) { idle, ready: *Linker, failed } = .idle,

    /// Of `Engine.func`.
    const Function = struct { x: *Store, f: wasmtime.Function };
    const Loaded = struct { x: *Store, functions: std.heap.ArenaAllocator };

    const gpa = std.heap.smp_allocator;

    pub fn engine(r: *Runner) Engine {
        return .{ .ctx = r, .vt = &.{ .load = load, .unload = unload, .func = func, .grow = grow, .call = call } };
    }

    fn linker(r: *Runner) ?*Linker {
        if (r.state == .idle) r.state = if (Linker.init(gpa, .fast, &.{.{ .module = "castle", .all = &natives }})) |l| .{ .ready = l } else |_| .failed;
        return if (r.state == .ready) r.state.ready else null;
    }

    fn load(ctx: *anyopaque, bytes: []const u8) ?Engine.Module {
        const r: *Runner = @ptrCast(@alignCast(ctx));
        var why: wasmtime.Why = .{};
        const linked = r.linker() orelse return null;
        const m = wasmtime.Module.load(bytes, .fast, &why) orelse {
            std.log.warn("castle: module refused: {s}", .{why.told()});
            return null;
        };
        defer m.deinit();
        const l = gpa.create(Loaded) catch return null;
        l.* = .{ .functions = .init(gpa), .x = Store.init(gpa, linked) catch {
            gpa.destroy(l);
            return null;
        } };
        if (!l.x.instantiate(m)) {
            std.log.warn("castle: module not started: {s}", .{l.x.why()});
            drop(l);
            return null;
        }
        return .{ .handle = l, .mem = l.x.memory() };
    }

    fn drop(l: *Loaded) void {
        l.x.deinit();
        l.functions.deinit();
        gpa.destroy(l);
    }

    fn unload(_: *anyopaque, m: Engine.Module) void {
        drop(@ptrCast(@alignCast(m.handle)));
    }

    const page = 64 * 1024;

    fn grow(_: *anyopaque, m: *Engine.Module, size: usize) bool {
        const l: *Loaded = @ptrCast(@alignCast(m.handle));
        // At least doubled: a range's texts are put in one by one.
        const want = std.mem.alignForward(usize, @max(size, 2 * m.mem.len), page);
        if (!l.x.grow((want - m.mem.len) / page)) return false;
        m.mem = l.x.memory();
        return m.mem.len >= size;
    }

    fn func(_: *anyopaque, m: Engine.Module, f: u32) ?*anyopaque {
        const l: *Loaded = @ptrCast(@alignCast(m.handle));
        var buf: [16]u8 = undefined;
        const found = l.x.function(std.fmt.bufPrint(&buf, "f{d}", .{f}) catch unreachable, "()") orelse return null;
        const p = l.functions.allocator().create(Function) catch return null;
        p.* = .{ .x = l.x, .f = found };
        return p;
    }

    fn call(_: *anyopaque, f: *anyopaque, frame: *Frame) bool {
        const p: *Function = @ptrCast(@alignCast(f));
        const before = running;
        running = frame;
        defer running = before;
        if (p.x.call(p.f, &.{})) return true;
        std.log.warn("castle: a formula did not run: {s}", .{p.x.why()});
        return false;
    }
};

/// The run the host's functions are called from.
threadlocal var running: *Frame = undefined;

/// The functions Castle imports (`ir.Import`).
const natives = blk: {
    const all = std.enums.values(castle.Import);
    var out: [all.len]wasmtime.Native = undefined;
    for (all, &out) |i, *n| n.* = .{
        .name = @tagName(i),
        .f = &native(i).f,
        .signature = switch (i.type()) {
            .host1 => "(F)F",
            .host2 => "(FF)F",
            .number => "(F)",
            .grow => "(i)i",
            .lookup => "(iiiiFiF)",
            else => unreachable,
        },
    };
    break :blk out;
};

fn native(comptime i: castle.Import) type {
    return struct {
        fn f(x: *Store, args: [*]u64) void {
            const ok = switch (comptime i.type()) {
                .host1 => give(args, castle.host.math1(i, float(args[0]))),
                .host2 => give(args, castle.host.math2(i, float(args[0]), float(args[1]))),
                .number => {
                    castle.host.number(running, float(args[0]));
                    return;
                },
                .grow => if (running.room(@as(u32, @bitCast(int(args[0]))))) |at| blk: {
                    args[0] = at;
                    break :blk true;
                } else false,
                .lookup => castle.host.lookup(running, @fromBackingInt(@intCast(int(args[0]))), int(args[1]), int(args[2]), slot(args[3..5]), slot(args[5..7])),
                else => comptime unreachable,
            };
            if (!ok) x.fail("no memory");
        }
        fn give(args: [*]u64, y: f64) bool {
            args[0] = @bitCast(y);
            return true;
        }
        fn float(y: u64) f64 {
            return @bitCast(y);
        }
        fn int(y: u64) i32 {
            return @bitCast(@as(u32, @truncate(y)));
        }
        fn slot(y: *const [2]u64) castle.Slot {
            return .{ .n = .{ .x = float(y[1]) }, .tag = @fromBackingInt(@intCast(int(y[0]))) };
        }
    };
}

test {
    _ = @import("run_test.zig");
    _ = @import("prompt_test.zig");
    _ = @import("run.zig");
    _ = @import("gom_test.zig");
    _ = @import("dispatch_test.zig");
    _ = @import("calls_test.zig");
    _ = @import("modules_test.zig");
    _ = @import("shared_test.zig");
}
