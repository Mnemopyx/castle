//! Wasm run by Wasmtime, through its C API: what the rest of this module
//! (`runner.zig`) and programs that take it need of an engine, and no more.
//!
//!     const l: *Linker = try .init(gpa, .fast, &.{.{ .module = "host", .all = &natives }});
//!     const m = Module.load(bytes, .fast, &why) orelse …;
//!     const x: *Store = try .init(gpa, l);
//!     if (!x.instantiate(m)) … x.why()
//!     var slots = [_]u64{2};
//!     if (!x.call(x.function("f", "(i)i").?, &slots)) … x.why()
//!
//! A module, once compiled, is any thread's; a store is one thread's at a
//! time, but for `Store.stop`. A number passes between Zig and Wasm as a
//! slot of 64 bits, the smaller ones in its lower part.

const std = @import("std");
const Allocator = std.mem.Allocator;
pub const c = @import("wasmtime");
/// Wasmtime's.
pub const version = c.WASMTIME_VERSION;
const shared = @import("shared.zig");
const Raw = c.wasmtime_val_raw_t;

/// The compiler a module is for. What meets must have the same one.
pub const Compiler = enum {
    /// Cranelift: the code runs fast.
    fast,
    /// Winch, where Wasmtime has it for sure: compiled in one pass, some
    /// three times as soon, and slower to run. For what runs once.
    quick,
    /// `fast`, for programs that read type information (`shared.zig`).
    types,
};

var lock: std.atomic.Mutex = .unlocked;
var engines: [3]?*c.wasm_engine_t = @splat(null);

/// The program's one engine for `compiler`, made on first use and there to
/// its end: from any thread.
fn engine(compiler: Compiler) error{NoEngine}!*c.wasm_engine_t {
    while (!lock.tryLock()) std.Thread.yield() catch {};
    defer lock.unlock();
    const one = &engines[@backingInt(compiler)];
    if (one.*) |e| return e;
    const g = c.wasm_config_new() orelse return error.NoEngine;
    // Of a thread's own (8 MB and more, all that run Wasm): past asc's
    // stack in memory, so a program too deep is told so by its own check.
    c.wasmtime_config_max_wasm_stack_set(g, 2 << 20);
    const winch = compiler == .quick and @import("builtin").cpu.arch == .x86_64;
    c.wasmtime_config_strategy_set(g, if (winch) c.WASMTIME_STRATEGY_WINCH else c.WASMTIME_STRATEGY_CRANELIFT);
    // It would start threads of its own.
    c.wasmtime_config_parallel_compilation_set(g, false);
    // Loops and calls look whether they are to stop.
    c.wasmtime_config_epoch_interruption_set(g, true);
    if (compiler == .types) shared.configure(g);
    one.* = c.wasm_engine_new_with_config(g) orelse return error.NoEngine;
    return one.*.?;
}

/// Why something did not go, as one line.
pub const Why = struct {
    buf: [300]u8 = undefined,
    len: usize = 0,

    pub fn told(w: *const Why) []const u8 {
        return w.buf[0..w.len];
    }
    fn set(w: *Why, all: []const u8) void {
        w.len = @min(all.len, w.buf.len);
        @memcpy(w.buf[0..w.len], all[0..w.len]);
    }
    /// What Wasmtime says of them; they are freed. It tells where it was, a
    /// line for each call, then why, the last line the cause of all.
    fn take(w: *Why, e: ?*c.wasmtime_error_t, t: ?*c.wasm_trap_t) void {
        var m: c.wasm_byte_vec_t = undefined;
        if (e) |x| {
            c.wasmtime_error_message(x, &m);
            c.wasmtime_error_delete(x);
        } else if (t) |x| {
            c.wasm_trap_message(x, &m);
            c.wasm_trap_delete(x);
        } else return;
        defer c.wasm_byte_vec_delete(&m);
        const all = std.mem.trimEnd(u8, @as([*]const u8, @ptrCast(m.data))[0..m.size], "\x00 \n");
        var last = std.mem.trimStart(u8, all[if (std.mem.lastIndexOfScalar(u8, all, '\n')) |i| i + 1 else 0..], " ");
        const digits = std.mem.indexOfNone(u8, last, "0123456789") orelse 0;
        if (digits > 0 and std.mem.startsWith(u8, last[digits..], ": ")) last = last[digits + 2 ..];
        const mark = "wasm trap: ";
        if (std.mem.startsWith(u8, last, mark)) last = last[mark.len..];
        w.set(if (std.mem.eql(u8, last, "wasm `unreachable` instruction executed")) "unreachable" else last);
    }
};

/// What a module's custom section `name` holds.
pub fn section(bytes: []const u8, name: []const u8) ?[]const u8 {
    var all: Sections = .init(bytes);
    while (all.next()) |x| if (x.id == 0) {
        var s: std.Io.Reader = .fixed(x.bytes);
        if (std.mem.eql(u8, text(&s) catch return null, name)) return s.buffered();
    };
    return null;
}

const Sections = struct {
    r: std.Io.Reader,

    fn init(bytes: []const u8) Sections {
        return .{ .r = .fixed(bytes[@min(8, bytes.len)..]) };
    }
    fn next(s: *Sections) ?struct { id: u8, bytes: []const u8 } {
        const id = s.r.takeByte() catch return null;
        return .{ .id = id, .bytes = text(&s.r) catch return null };
    }
};
/// Bytes, after how many they are.
fn text(r: *std.Io.Reader) ![]const u8 {
    return r.take(try r.takeLeb128(u32));
}

/// What a module asks of the host. Of its bytes, valid (`validate`): there
/// is nothing to compile first.
pub const Imports = struct {
    r: std.Io.Reader,
    left: u32,

    pub const Import = struct { module: []const u8, name: []const u8 };

    pub fn of(bytes: []const u8) Imports {
        var all: Sections = .init(bytes);
        while (all.next()) |x| if (x.id == 2) {
            var r: std.Io.Reader = .fixed(x.bytes);
            const n = r.takeLeb128(u32) catch 0;
            return .{ .r = r, .left = n };
        };
        return .{ .r = .fixed(""), .left = 0 };
    }
    pub fn next(all: *Imports) ?Import {
        if (all.left == 0) return null;
        all.left -= 1;
        return all.take() catch null;
    }
    fn take(all: *Imports) !Import {
        const r = &all.r;
        const x: Import = .{ .module = try text(r), .name = try text(r) };
        switch (try r.takeByte()) {
            0 => _ = try r.takeLeb128(u32),
            1 => {
                _ = try r.takeByte();
                try limits(r);
            },
            2 => try limits(r),
            3 => try r.discardAll(2),
            else => return error.Unknown,
        }
        return x;
    }
    fn limits(r: *std.Io.Reader) !void {
        const flags = try r.takeByte();
        _ = try r.takeLeb128(u64);
        if (flags & 1 != 0) _ = try r.takeLeb128(u64);
    }
};

/// Whether it is Wasm that would load; far sooner than loading it.
pub fn validate(bytes: []const u8, why: *Why) bool {
    const e = engine(.fast) catch {
        why.set("Wasmtime did not start");
        return false;
    };
    why.take(c.wasmtime_module_validate(e, bytes.ptr, bytes.len) orelse return true, null);
    return false;
}

/// A module compiled.
pub const Module = struct {
    m: *c.wasmtime_module_t,

    pub fn load(bytes: []const u8, compiler: Compiler, why: *Why) ?Module {
        const e = engine(compiler) catch {
            why.set("Wasmtime did not start");
            return null;
        };
        var m: ?*c.wasmtime_module_t = null;
        if (c.wasmtime_module_new(e, bytes.ptr, bytes.len, &m)) |x| {
            why.take(x, null);
            return null;
        }
        return .{ .m = m.? };
    }
    /// Stores that have an instance of it go on.
    pub fn deinit(m: Module) void {
        c.wasmtime_module_delete(m.m);
    }
};

/// The most numbers a function takes or gives here.
pub const most = 34;

/// A function of the host's. `signature` has a letter for each number it
/// takes, and after `)` what it gives: `i` and `I` for integers of 32 and 64
/// bits, `f` and `F` for floats. Its arguments are in `slots`, its result
/// goes in the first.
pub const Native = struct {
    name: []const u8,
    signature: []const u8,
    f: *const fn (x: *Store, slots: [*]u64) void,
};
/// Those of one import module. They are there as long as what is linked.
pub const Natives = struct { module: []const u8, all: []const Native };

/// What stores give the modules they run.
pub const Linker = struct {
    gpa: Allocator,
    compiler: Compiler,
    l: *c.wasmtime_linker_t,

    pub const Error = Allocator.Error || error{NoEngine};

    pub fn init(gpa: Allocator, compiler: Compiler, natives: []const Natives) Error!*Linker {
        const l = try gpa.create(Linker);
        errdefer gpa.destroy(l);
        l.* = .{ .gpa = gpa, .compiler = compiler, .l = c.wasmtime_linker_new(try engine(compiler)) orelse return error.NoEngine };
        errdefer c.wasmtime_linker_delete(l.l);
        for (natives) |n| try l.add(n);
        return l;
    }
    pub fn deinit(l: *Linker) void {
        c.wasmtime_linker_delete(l.l);
        l.gpa.destroy(l);
    }
    pub fn add(l: *Linker, natives: Natives) error{NoEngine}!void {
        for (natives.all) |*n| {
            const t = typeOf(n.signature);
            defer c.wasm_functype_delete(t);
            const e = c.wasmtime_linker_define_func_unchecked(l.l, natives.module.ptr, natives.module.len, n.name.ptr, n.name.len, t, &called, @constCast(n), null) orelse continue;
            var why: Why = .{};
            why.take(e, null);
            std.log.err("castle: {s}.{s}: {s}", .{ natives.module, n.name, why.told() });
            return error.NoEngine;
        }
    }
};

fn typeOf(signature: []const u8) ?*c.wasm_functype_t {
    var lists: [2]c.wasm_valtype_vec_t = undefined;
    var vals: [most]?*c.wasm_valtype_t = undefined;
    const close = std.mem.indexOfScalar(u8, signature, ')').?;
    for (&lists, [2][]const u8{ signature[1..close], signature[close + 1 ..] }) |*l, letters| {
        for (letters, vals[0..letters.len]) |x, *v| v.* = c.wasm_valtype_new(switch (x) {
            'i' => c.WASM_I32,
            'I' => c.WASM_I64,
            'f' => c.WASM_F32,
            'F' => c.WASM_F64,
            else => unreachable,
        });
        c.wasm_valtype_vec_new(l, letters.len, &vals);
    }
    return c.wasm_functype_new(&lists[0], &lists[1]);
}

fn slotOf(r: *Raw) *u64 {
    return @ptrCast(r);
}

fn called(data: ?*anyopaque, caller: ?*c.wasmtime_caller_t, all: [*c]Raw, n: usize) callconv(.c) ?*c.wasm_trap_t {
    const f: *const Native = @ptrCast(@alignCast(data));
    const x: *Store = @ptrCast(@alignCast(c.wasmtime_context_get_data(c.wasmtime_caller_context(caller))));
    const outer = x.caller;
    x.caller = caller;
    defer x.caller = outer;
    var slots: [most]u64 = undefined;
    for (all[0..n], slots[0..n]) |*r, *s| s.* = slotOf(r).*;
    f.f(x, &slots);
    if (x.reason.len > 0) return c.wasmtime_trap_new(x.reason.told().ptr, x.reason.len);
    if (n > 0) slotOf(@ptrCast(all)).* = slots[0];
    return null;
}

pub const Function = struct { f: c.wasmtime_func_t };

/// A program's memory, its instance, and what the host's functions need to
/// know of it. It must not move.
pub const Store = struct {
    gpa: Allocator,
    linker: *Linker,
    store: *c.wasmtime_store_t,
    cx: *c.wasmtime_context_t,
    /// The last one made; all are there until the store goes.
    inst: ?c.wasmtime_instance_t = null,
    mem: ?c.wasmtime_memory_t = null,
    /// The Wasm that called the host's function now running.
    caller: ?*c.wasmtime_caller_t = null,
    reason: Why = .{},
    stopping: std.atomic.Value(bool) = .init(false),
    /// The caller's.
    data: ?*anyopaque = null,

    pub fn init(gpa: Allocator, l: *Linker) Linker.Error!*Store {
        const x = try gpa.create(Store);
        errdefer gpa.destroy(x);
        const s = c.wasmtime_store_new(try engine(l.compiler), x, null) orelse return error.NoEngine;
        x.* = .{ .gpa = gpa, .linker = l, .store = s, .cx = c.wasmtime_store_context(s).? };
        c.wasmtime_store_epoch_deadline_callback(s, &tick, x, null);
        c.wasmtime_context_set_epoch_deadline(x.cx, 1);
        return x;
    }
    pub fn deinit(x: *Store) void {
        c.wasmtime_store_delete(x.store);
        x.gpa.destroy(x);
    }

    /// The engine's epoch goes for every store: the others go on.
    fn tick(_: ?*const c.wasmtime_context_t, data: ?*anyopaque, delta: [*c]u64, kind: [*c]c.wasmtime_update_deadline_kind_t) callconv(.c) ?*c.wasmtime_error_t {
        const x: *Store = @ptrCast(@alignCast(data));
        if (x.stopping.load(.acquire)) return c.wasmtime_error_new("stopped");
        delta.* = 1;
        kind.* = c.WASMTIME_UPDATE_DEADLINE_CONTINUE;
        return null;
    }
    /// Ends what it is running, from any thread: at its next turn of a loop
    /// or call the call into it fails, as does a later one, until `clear`.
    /// It is not to be freed meanwhile.
    pub fn stop(x: *Store) void {
        x.stopping.store(true, .release);
        c.wasmtime_engine_increment_epoch(engine(x.linker.compiler) catch unreachable);
    }

    /// Memory of the host's own, which modules import; before the first.
    pub fn provide(x: *Store, module: []const u8, name: []const u8, pages: u32) error{NoEngine}!void {
        var ty: ?*c.wasm_memorytype_t = null;
        if (c.wasmtime_memorytype_new(pages, true, 1 << 16, false, false, 16, &ty) != null) return error.NoEngine;
        defer c.wasm_memorytype_delete(ty);
        var e: c.wasmtime_extern_t = .{ .kind = c.WASMTIME_EXTERN_MEMORY, .of = undefined };
        if (c.wasmtime_memory_new(x.cx, ty, &e.of.memory) != null) return error.NoEngine;
        if (c.wasmtime_linker_define(x.linker.l, x.cx, module.ptr, module.len, name.ptr, name.len, &e) != null) return error.NoEngine;
        x.mem = e.of.memory;
    }

    /// Type information, for modules that import it; the compiler is
    /// `.types`.
    pub fn provideTypes(x: *Store, types: *const shared.Types) error{NoEngine}!void {
        var e: c.wasmtime_extern_t = .{ .kind = c.WASMTIME_EXTERN_MEMORY, .of = .{ .memory = try types.memory(x.cx) } };
        const module, const name = shared.from;
        if (c.wasmtime_linker_define(x.linker.l, x.cx, module.ptr, module.len, name.ptr, name.len, &e)) |y| {
            c.wasmtime_error_delete(y);
            return error.NoEngine;
        }
    }

    /// Makes an instance of `m` and runs its start; false: it did not get
    /// through, see `why`.
    pub fn instantiate(x: *Store, m: Module) bool {
        if (x.caller == null) x.reason.len = 0;
        x.inst = null;
        var inst: c.wasmtime_instance_t = undefined;
        var t: ?*c.wasm_trap_t = null;
        const e = c.wasmtime_linker_instantiate(x.linker.l, x.cx, m.m, &inst, &t);
        if (e != null or t != null) return x.ended(e, t);
        x.inst = inst;
        if (x.mem == null) if (x.exported("memory")) |y| if (y.kind == c.WASMTIME_EXTERN_MEMORY) {
            x.mem = y.of.memory;
        };
        return true;
    }

    fn ended(x: *Store, e: ?*c.wasmtime_error_t, t: ?*c.wasm_trap_t) bool {
        // What stopped it first is the reason.
        if (x.reason.len == 0) x.reason.take(e, t) else {
            if (e) |y| c.wasmtime_error_delete(y);
            if (t) |y| c.wasm_trap_delete(y);
        }
        return false;
    }

    /// Of the instance; while its start is running, of what called the host.
    fn exported(x: *const Store, name: []const u8) ?c.wasmtime_extern_t {
        var y: c.wasmtime_extern_t = undefined;
        const found = if (x.inst) |*i|
            c.wasmtime_instance_export_get(x.cx, i, name.ptr, name.len, &y)
        else if (x.caller) |k|
            c.wasmtime_caller_export_get(k, name.ptr, name.len, &y)
        else
            false;
        return if (found) y else null;
    }

    /// The function it exports as `name`; null: it has none, or one that is
    /// not of this signature (`Native.signature`).
    pub fn function(x: *const Store, name: []const u8, signature: ?[]const u8) ?Function {
        const y = x.exported(name) orelse return null;
        if (y.kind != c.WASMTIME_EXTERN_FUNC) return null;
        const f: Function = .{ .f = y.of.func };
        if (signature) |s| {
            var buf: [2 * most + 2]u8 = undefined;
            if (!std.mem.eql(u8, s, x.signatureOf(f, &buf) orelse return null)) return null;
        }
        return f;
    }
    /// Null: it has other things than numbers, or too many.
    pub fn signatureOf(x: *const Store, f: Function, buf: *[2 * most + 2]u8) ?[]const u8 {
        const t = c.wasmtime_func_type(x.cx, &f.f);
        defer c.wasm_functype_delete(t);
        buf[0] = '(';
        var n: usize = 1;
        for ([2]*const c.wasm_valtype_vec_t{ c.wasm_functype_params(t), c.wasm_functype_results(t) }, 0..) |all, i| {
            if (all.size > most) return null;
            for (0..all.size) |k| {
                buf[n] = switch (c.wasm_valtype_kind(all.data[k])) {
                    c.WASM_I32 => 'i',
                    c.WASM_I64 => 'I',
                    c.WASM_F32 => 'f',
                    c.WASM_F64 => 'F',
                    else => return null,
                };
                n += 1;
            }
            if (i == 0) {
                buf[n] = ')';
                n += 1;
            }
        }
        return buf[0..n];
    }

    /// Calls a function with what `slots` holds, one for each number it
    /// takes or gives, whichever are more; what it gives is there after.
    /// False: it was stopped, see `why`.
    pub fn call(x: *Store, f: Function, slots: []u64) bool {
        if (x.caller == null) x.reason.len = 0;
        var raw: [most]Raw = undefined;
        for (slots, raw[0..slots.len]) |s, *r| slotOf(r).* = s;
        var t: ?*c.wasm_trap_t = null;
        const e = c.wasmtime_func_call_unchecked(x.cx, &f.f, &raw, slots.len, &t);
        if (e != null or t != null) return x.ended(e, t);
        for (slots, raw[0..slots.len]) |*s, *r| s.* = slotOf(r).*;
        return true;
    }

    /// Why it was stopped; empty: it was not.
    pub fn why(x: *const Store) []const u8 {
        return x.reason.told();
    }
    /// A host's function ends the program that called it. What stopped it
    /// first is the reason.
    pub fn fail(x: *Store, reason: []const u8) void {
        if (x.reason.len == 0) x.reason.set(reason);
    }
    pub fn clear(x: *Store) void {
        x.reason.len = 0;
        x.stopping.store(false, .release);
    }

    /// All of its memory, where it is until it grows; empty: it has none.
    pub fn memory(x: *const Store) []align(8) u8 {
        const m = x.mem orelse blk: {
            const y = x.exported("memory") orelse return &.{};
            if (y.kind != c.WASMTIME_EXTERN_MEMORY) return &.{};
            break :blk y.of.memory;
        };
        const p: [*]align(8) u8 = @ptrCast(@alignCast(c.wasmtime_memory_data(x.cx, &m) orelse return &.{}));
        return p[0..c.wasmtime_memory_data_size(x.cx, &m)];
    }
    /// `size` bytes at a program's address; null: they are not all in it.
    pub fn at(x: *const Store, address: u32, size: u32) ?[]u8 {
        const all = x.memory();
        return if (@as(u64, address) + size <= all.len) all[address..][0..size] else null;
    }
    pub fn grow(x: *Store, pages: u64) bool {
        var before: u64 = 0;
        const e = c.wasmtime_memory_grow(x.cx, &(x.mem orelse return false), pages, &before) orelse return true;
        c.wasmtime_error_delete(e);
        return false;
    }

    /// A number of 32 bits the program exports, changing.
    pub fn global(x: *const Store, name: []const u8) ?u32 {
        const y = x.exported(name) orelse return null;
        if (y.kind != c.WASMTIME_EXTERN_GLOBAL) return null;
        var v: c.wasmtime_val_t = undefined;
        c.wasmtime_global_get(x.cx, &y.of.global, &v);
        return if (v.kind == c.WASMTIME_I32) @bitCast(v.of.i32) else null;
    }
    pub fn setGlobal(x: *Store, name: []const u8, value: u32) void {
        const y = x.exported(name) orelse return;
        const v: c.wasmtime_val_t = .{ .kind = c.WASMTIME_I32, .of = .{ .i32 = @bitCast(value) } };
        if (c.wasmtime_global_set(x.cx, &y.of.global, &v)) |e| c.wasmtime_error_delete(e);
    }
};
