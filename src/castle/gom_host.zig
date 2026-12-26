//! The host's half of classes marked `@gom` (`gom.zig`): their objects in
//! gom4z's memory, their classes in its type table, their `$state`, `$prop`
//! and `$derived` in its reactive layer. A program's imports from "gom" are
//! answered here, for whatever runs its module.
//!
//! An object the program makes is kept, here and in Wasm's memory, until
//! `deinit`. All a program writes in one call into it is one transaction.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("wamr");
pub const gom4z = @import("gom4z");
const castle = @import("castle");
const calls = @import("calls.zig");
const model = gom4z.model;
const react = gom4z.react;
const units = gom4z.units;
const Description = castle.Description;
const Obj = gom4z.Obj;
const TypeId = gom4z.TypeId;
const Quantity = units.Quantity;

pub const Error = react.Error || model.Error || units.Error || error{ Stopped, NoEngine };

/// gom4z's registry, the reactive layer's definitions and one context over
/// them, where the caller has none of its own to share. It must not move.
pub const World = struct {
    registry: gom4z.Registry = .{},
    react: gom4z.React = undefined,
    /// Its objects' transactions and reactive state.
    cx: gom4z.Context = undefined,

    pub fn init(w: *World, gpa: Allocator) void {
        w.registry = .{ .structure_guard = true };
        w.react = .{ .r = &w.registry, .al = gpa };
        w.cx = .init(&w.react, gpa);
    }
    pub fn deinit(w: *World) void {
        const gpa = w.react.al;
        w.cx.deinit();
        w.react.deinit();
        w.registry.deinit(gpa);
    }
};

/// The host whose program is running on this thread.
pub threadlocal var current: ?*Gom = null;

/// One program's classes and objects. It must not move.
pub const Gom = struct {
    gpa: Allocator,
    /// The classes' names and what else lives as long as they do.
    arena: std.heap.ArenaAllocator,
    /// Where its objects live; its classes are defined in `cx.rt`.
    cx: *gom4z.Context,
    classes: []Class = &.{},
    fields: []Field = &.{},
    objects: std.AutoArrayHashMapUnmanaged(u32, Obj) = .empty,
    addresses: std.AutoHashMapUnmanaged(usize, u32) = .empty,
    /// Of the program's other objects, how many fields hold each, and which
    /// each holds.
    pins: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    held: std.AutoHashMapUnmanaged(struct { usize, u32 }, u32) = .empty,
    env: c.wasm_exec_env_t = null,
    deriving: ?*Deriving = null,
    /// The next value written is a limit of this field's.
    limit: ?struct { field: u32, max: bool } = null,

    pub const Class = struct {
        name: []const u8,
        parent: ?u32,
        type: TypeId,
        /// `create` may make one.
        made: bool,
        fields: []const u32,
    };
    /// `Description.Holds`, its units gom4z's.
    pub const Holds = union(enum) {
        number: Description.Number,
        /// The program's numbers are in this; what it was set to from
        /// outside is kept as it was.
        quantity: units.Unit,
        ref: u32,
        /// Its class, with its file.
        object: []const u8,
    };
    pub const Field = struct {
        name: []const u8,
        holds: Holds,
        role: Description.Role,
        type: TypeId,
        gom: *Gom,
        number: u32,
        min: ?[]const u8 = null,
        max: ?[]const u8 = null,

        fn cell(f: *const Field, class: TypeId) *react.Cell {
            const rt = f.gom.cx.rt;
            return &rt.cells.items[rt.findCell(class, f.name).?];
        }
        /// "10 mm to 200 mm"; empty: it has none.
        pub fn limits(f: *const Field, w: *std.Io.Writer) std.Io.Writer.Error!void {
            if (f.min == null and f.max == null) return;
            if (f.min == null) try w.writeAll("at most ");
            if (f.min) |m| try f.write(m, w);
            if (f.min != null) try w.writeAll(if (f.max == null) " or more" else " to ");
            if (f.max) |m| try f.write(m, w);
        }
        fn write(f: *const Field, bytes: []const u8, w: *std.Io.Writer) std.Io.Writer.Error!void {
            switch (f.holds) {
                .quantity => {
                    var buf: [96]u8 = undefined;
                    try w.writeAll(std.mem.bytesToValue(Quantity, bytes).format(&buf));
                },
                .number => |n| switch (n) {
                    .bool => try w.writeAll(if (bytes[0] != 0) "true" else "false"),
                    inline else => |t| try w.print("{d}", .{std.mem.bytesToValue(Zig(t), bytes)}),
                },
                .ref => |k| try w.print("({s})", .{f.gom.classes[k].name}),
                .object => try w.writeAll("(object)"),
            }
        }
        pub fn shown(f: *const Field) bool {
            return f.holds == .quantity or f.holds == .number;
        }
    };
    const Deriving = struct { obj: Obj, field: u32, out: []u8, done: bool = false, ctx: *react.Ctx, outer: ?*const Deriving };

    /// Defines what `of` describes in `rt`'s type table.
    pub fn init(g: *Gom, gpa: Allocator, cx: *gom4z.Context, of: Description) Error!void {
        g.* = .{ .gpa = gpa, .arena = .init(gpa), .cx = cx };
        const rt = cx.rt;
        errdefer g.arena.deinit();
        const a = g.arena.allocator();
        const r = rt.r;
        const al = rt.al;
        g.classes = try a.alloc(Class, of.classes.len);
        var n: usize = 0;
        for (of.classes) |k| n += k.fields.len;
        g.fields = try a.alloc(Field, n);
        // To any object: classes name each other, and the compiler has
        // checked which is which.
        const reference = try r.add(al, .{ .name = "", .size = @sizeOf(gom4z.RefSlot), .alignment = .of(gom4z.RefSlot), .type = .{ .ref = .none } });
        for (of.classes, g.classes) |k, *to| {
            var fields: std.ArrayList(gom4z.Field) = .empty;
            var state: std.ArrayList(gom4z.React.StateDef) = .empty;
            var derived: std.ArrayList(gom4z.React.DerivedDef) = .empty;
            const numbers = try a.alloc(u32, k.fields.len);
            var size: usize = 0;
            for (k.fields, numbers) |f, *number| {
                number.* = f.number;
                const x = &g.fields[f.number];
                x.* = .{ .name = try a.dupe(u8, f.name), .holds = switch (f.type) {
                    .quantity => |q| .{ .quantity = try unitOf(a, q) },
                    .object => |of_class| .{ .object = try a.dupe(u8, of_class) },
                    inline else => |t, tag| @unionInit(Holds, @tagName(tag), t),
                }, .role = f.role, .number = f.number, .gom = g, .type = switch (f.type) {
                    .ref => reference,
                    .object => try r.valueType(al, u32),
                    .number => |t| switch (t) {
                        inline else => |u| try r.valueType(al, Zig(u)),
                    },
                    .quantity => try r.valueType(al, Quantity),
                } };
                if (f.role == .derived) {
                    try derived.append(a, .{ .name = x.name, .type = x.type, .call = .{ .ctx = x, .run = derive } });
                    continue;
                }
                const info = r.get(x.type).?;
                size = info.alignment.forward(size);
                try fields.append(a, .{ .name = x.name, .type = x.type, .offset = @intCast(size) });
                size += info.size;
                if (f.role != .plain) try state.append(a, .{ .name = x.name, .param = if (f.role == .prop) .{ .at_most = switch (f.type) {
                    .quantity => react.atMost(Quantity),
                    .number => |t| switch (t) {
                        .bool => null,
                        inline else => |u| react.atMost(Zig(u)),
                    },
                    else => null,
                } } else null });
            }
            const name = try a.dupe(u8, k.name);
            to.* = .{ .name = name, .parent = k.parent, .made = k.made, .fields = numbers, .type = try r.defineClass(al, name, try r.namespace(al, .none, try a.dupe(u8, k.full_name)), if (k.parent) |p| g.classes[p].type else .none, fields.items, std.mem.alignForward(usize, size, 16), .@"16") };
            try rt.registerClass(to.type, state.items, derived.items);
        }
    }

    /// Before the module's instance goes; its objects go with it.
    pub fn deinit(g: *Gom) void {
        const t = &g.cx.txns;
        t.begin();
        for (g.objects.values()) |o| t.destroy(o) catch {};
        t.end();
        g.objects.deinit(g.gpa);
        g.addresses.deinit(g.gpa);
        g.pins.deinit(g.gpa);
        g.held.deinit(g.gpa);
        g.arena.deinit();
    }

    /// An object of the program's class `k`, by its constructor.
    pub fn create(g: *Gom, k: u32) Error!Obj {
        var buf: [32]u8 = undefined;
        var slots = [_]u32{0};
        g.cx.txns.begin();
        defer g.cx.txns.end();
        try g.call(std.fmt.bufPrintSentinel(&buf, "gom:new:{d}", .{k}, 0) catch unreachable, &slots);
        return g.objects.get(slots[0]) orelse error.Stopped;
    }

    /// A field of `obj`'s, or of a class above.
    pub fn field(g: *const Gom, obj: Obj, name: []const u8) ?*const Field {
        var i: ?u32 = for (g.classes, 0..) |k, i| {
            if (k.type == obj.type) break @intCast(i);
        } else null;
        while (i) |k| : (i = g.classes[k].parent) for (g.classes[k].fields) |n| {
            if (std.mem.eql(u8, g.fields[n].name, name)) return &g.fields[n];
        };
        return null;
    }

    /// A parameter set from text: "90" (in the unit it has), "3.5 in".
    pub fn set(g: *Gom, obj: Obj, f: *const Field, text: []const u8) Error!void {
        var room: [16]u8 align(16) = undefined;
        const bytes = switch (f.holds) {
            .quantity => |own| blk: {
                const was = std.mem.bytesToValue(Quantity, (g.cx.read(obj, f.name) catch return error.Stopped).bytes);
                const q = try Quantity.parse(text, was.unit);
                if (!q.dim().eql(own.dim())) return error.DimensionMismatch;
                room = raw(q);
                break :blk &room;
            },
            .number => |n| switch (n) {
                .bool => blk: {
                    room[0] = if (std.mem.eql(u8, text, "true")) 1 else if (std.mem.eql(u8, text, "false")) 0 else return error.BadNumber;
                    break :blk room[0..1];
                },
                inline else => |t| blk: {
                    const T = Zig(t);
                    const v: T = if (@typeInfo(T) == .float) std.fmt.parseFloat(T, text) catch return error.BadNumber else std.fmt.parseInt(T, text, 10) catch return error.BadNumber;
                    @memcpy(room[0..@sizeOf(T)], std.mem.asBytes(&v));
                    break :blk room[0..@sizeOf(T)];
                },
            },
            else => return error.WrongType,
        };
        g.cx.txns.begin();
        defer g.cx.txns.end();
        try g.cx.write(obj, f.name, f.type, bytes);
    }

    /// Writes a field's value, up to date.
    pub fn show(g: *Gom, obj: Obj, f: *const Field, w: *std.Io.Writer) (Error || std.Io.Writer.Error)!void {
        const v = g.cx.read(obj, f.name) catch return error.Stopped;
        try f.write(v.bytes, w);
    }

    /// The instance's address of `obj`.
    pub fn addressOf(g: *const Gom, obj: Obj) ?u32 {
        return g.addresses.get(obj.addr());
    }

    /// A field as the program reads it: what a `$derived` being worked out
    /// reads, it depends on. For what else the host gives a program.
    pub fn readFor(g: *Gom, obj: Obj, name: []const u8) anyerror!react.Value {
        return if (g.deriving) |d| d.ctx.read(obj, name) else g.cx.read(obj, name);
    }

    /// Whether this `$derived` field is being worked out now, be it for
    /// another. The host learns of no other end when the program is stopped
    /// in the middle of it.
    pub fn working(g: *const Gom, obj: Obj, name: []const u8) bool {
        var at_: ?*const Deriving = g.deriving;
        while (at_) |d| : (at_ = d.outer) if (d.obj.addr() == obj.addr() and std.mem.eql(u8, g.fields[d.field].name, name)) return true;
        return false;
    }

    /// The object the program has at this address.
    pub fn at(g: *const Gom, address: u32) ?Obj {
        return g.objects.get(address);
    }

    // The program's side

    /// Calls an export; its result is in `slots`. One that is stopped leaves
    /// the program as it was called in, but for what it wrote.
    fn call(g: *Gom, name: [*:0]const u8, slots: []u32) error{Stopped}!void {
        const outer = current;
        current = g;
        defer current = outer;
        const inst = c.wasm_runtime_get_module_inst(g.env);
        const f = c.wasm_runtime_lookup_function(inst, name) orelse return error.Stopped;
        var stack: c.wasm_global_inst_t = undefined;
        const top: ?*u32 = if (c.wasm_runtime_get_export_global_inst(inst, "__stack_pointer", &stack)) @ptrCast(@alignCast(stack.global_data)) else null;
        const was = if (top) |t| t.* else 0;
        if (c.wasm_runtime_call_wasm(g.env, f, @intCast(slots.len), slots.ptr)) return;
        if (top) |t| t.* = was;
        return error.Stopped;
    }

    /// Ends the program, saying why.
    fn stop(g: *Gom, comptime why: []const u8, args: anytype) void {
        const inst = c.wasm_runtime_get_module_inst(g.env);
        // What stopped it first is the reason.
        if (c.wasm_runtime_get_exception(inst) != null) return;
        var buf: [120]u8 = undefined;
        var w: std.Io.Writer = .fixed(buf[0 .. buf.len - 1]);
        w.print(why, args) catch {};
        buf[w.end] = 0;
        c.wasm_runtime_set_exception(inst, @ptrCast(&buf));
    }

    fn failed(g: *Gom, f: *const Field, value: ?[]const u8, e: anyerror) void {
        var buf: [96]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        switch (e) {
            error.OutOfRange => {
                f.write(value.?, &w) catch {};
                w.writeAll(" is not in ") catch {};
                f.limits(&w) catch {};
                g.stop("{s}: {s}", .{ f.name, w.buffered() });
            },
            error.Cycle => g.stop("{s} depends on itself", .{f.name}),
            error.Stopped => g.stop("{s} could not be worked out", .{f.name}),
            error.OutOfMemory => g.stop("no memory", .{}),
            else => g.stop("{s}: {t}", .{ f.name, e }),
        }
    }

    fn objectAt(g: *Gom, slot: u64) ?Obj {
        return g.objects.get(@truncate(slot)) orelse {
            g.stop("no object of a class marked @gom", .{});
            return null;
        };
    }

    fn made(g: *Gom, slots: [*]u64) !void {
        if (g.deriving) |d| return g.stop("a $derived ({s}) makes no object of a class marked @gom", .{g.fields[d.field].name});
        const address: u32 = @truncate(slots[0]);
        var pin = [_]u32{address};
        try g.call("__pin", &pin);
        try g.objects.ensureUnusedCapacity(g.gpa, 1);
        try g.addresses.ensureUnusedCapacity(g.gpa, 1);
        const t = &g.cx.txns;
        t.begin();
        defer t.end();
        const obj = try t.create(g.classes[@as(u32, @truncate(slots[1]))].type);
        g.objects.putAssumeCapacity(address, obj);
        g.addresses.putAssumeCapacity(obj.addr(), address);
        try g.cx.track(obj);
    }

    fn get(g: *Gom, slots: [*]u64) ?struct { *const Field, []const u8 } {
        const obj = g.objectAt(slots[0]) orelse return null;
        const f = &g.fields[@as(u32, @truncate(slots[1]))];
        const v = (if (g.deriving) |d| d.ctx.read(obj, f.name) else g.cx.read(obj, f.name)) catch |e| {
            g.failed(f, null, e);
            return null;
        };
        return .{ f, v.bytes };
    }

    fn put(g: *Gom, slots: [*]u64, v: []const u8) void {
        const obj = g.objectAt(slots[0]) orelse return;
        const f = &g.fields[@as(u32, @truncate(slots[1]))];
        g.putIn(obj, f, v) catch |e| g.failed(f, v, e);
    }

    fn putIn(g: *Gom, obj: Obj, f: *Field, v: []const u8) !void {
        if (g.limit) |l| {
            g.limit = null;
            const to = if (l.max) &f.max else &f.min;
            if (to.*) |was| {
                if (!std.mem.eql(u8, was, v)) g.stop("{s}: its limits are the class's, the same for every object", .{f.name});
                return;
            }
            to.* = try g.arena.allocator().dupe(u8, v);
            const p = &f.cell(obj.type).param.?;
            p.min = f.min;
            p.max = f.max;
            return;
        }
        if (g.deriving) |d| {
            if (!d.obj.eql(obj) or d.field != f.number) return g.stop("a $derived ({s}) cannot write state: {s}", .{ g.fields[d.field].name, f.name });
            if (f.holds == .object) try g.hold(obj, f, v);
            @memcpy(d.out, v);
            d.done = true;
            return;
        }
        const t = &g.cx.txns;
        t.begin();
        defer t.end();
        if (f.holds == .ref) {
            const to = std.mem.bytesToValue(gom4z.RefSlot, v).get();
            if (f.role != .plain) return g.cx.writeRef(obj, f.name, to);
            return t.setRef(obj, @ptrCast(@alignCast(g.cx.rt.r.fieldOf(obj, f.name).?.ptr)), to);
        }
        if (f.holds == .object) try g.hold(obj, f, v);
        if (f.role != .plain) return g.cx.write(obj, f.name, f.type, v);
        @memcpy(@as([*]u8, @ptrCast(g.cx.rt.r.fieldOf(obj, f.name).?.ptr)), v);
    }

    /// The program's collector leaves alone what a field here holds, and
    /// may have what it held.
    fn hold(g: *Gom, obj: Obj, f: *const Field, v: []const u8) !void {
        const new = std.mem.bytesToValue(u32, v);
        const holds = try g.held.getOrPutValue(g.gpa, .{ obj.addr(), f.number }, 0);
        const old = holds.value_ptr.*;
        if (new == old) return;
        holds.value_ptr.* = new;
        if (new != 0) {
            const n = try g.pins.getOrPutValue(g.gpa, new, 0);
            n.value_ptr.* += 1;
            if (n.value_ptr.* == 1) {
                var slot = [_]u32{new};
                try g.call("__pin", &slot);
            }
        }
        if (old != 0) {
            const n = g.pins.getPtr(old).?;
            n.* -= 1;
            if (n.* == 0) {
                _ = g.pins.remove(old);
                var slot = [_]u32{old};
                try g.call("__unpin", &slot);
            }
        }
    }

    /// Works out a derived field for the reactive layer.
    fn derive(ctx: ?*anyopaque, in: *react.Ctx, obj: Obj, out: []u8) anyerror!void {
        const f: *const Field = @ptrCast(@alignCast(ctx));
        const g = f.gom;
        var d: Deriving = .{ .obj = obj, .field = f.number, .out = out, .ctx = in, .outer = g.deriving };
        const outer = g.deriving;
        g.deriving = &d;
        defer g.deriving = outer;
        // A value this one read before may just have been stopped, brought up
        // to date ahead of it. Left standing, that would stop this one before
        // it read anything, and it would never be worked out again.
        c.wasm_runtime_clear_exception(c.wasm_runtime_get_module_inst(g.env));
        var buf: [32]u8 = undefined;
        var slot = [_]u32{g.addressOf(obj) orelse return error.Stopped};
        try g.call(std.fmt.bufPrintSentinel(&buf, "gom:derive:{d}", .{f.number}, 0) catch unreachable, &slot);
        if (!d.done) return error.Stopped;
    }
};

fn Zig(comptime n: Description.Number) type {
    return switch (n) {
        .bool => bool,
        .i8 => i8,
        .u8 => u8,
        .i16 => i16,
        .u16 => u16,
        .i32 => i32,
        .u32 => u32,
        .i64 => i64,
        .u64 => u64,
        .f32 => f32,
        .f64 => f64,
    };
}

/// gom4z's for a unit of the program's, whose own it may not know yet.
fn unitOf(a: Allocator, u: *const castle.Unit) Error!units.Unit {
    for (u.factors) |f| if (f.of.symbol == null) {
        _ = try calls.declared(f.of.name, f.of.size, f.of.dim);
    };
    return units.parseUnit(try u.symbol(a));
}

// What the program imports

pub fn register() bool {
    return c.wasm_runtime_register_natives_raw("gom", &natives, natives.len);
}
pub fn unregister() void {
    _ = c.wasm_runtime_unregister_natives("gom", &natives);
}

var natives = [_]c.NativeSymbol{
    native("made", made, "(ii)"),
    native("limit", limit, "(ii)"),
    native("get_i32", getter(.i32), "(ii)i"),
    native("get_i64", getter(.i64), "(ii)I"),
    native("get_f32", getter(.f32), "(ii)f"),
    native("get_f64", getter(.f64), "(ii)F"),
    native("set_i32", setter(.i32), "(iii)"),
    native("set_i64", setter(.i64), "(iiI)"),
    native("set_f32", setter(.f32), "(iif)"),
    native("set_f64", setter(.f64), "(iiF)"),
};

const Env = c.wasm_exec_env_t;
fn native(name: [*:0]const u8, comptime f: fn (*Gom, [*]u64) void, signature: [*:0]const u8) c.NativeSymbol {
    return .{
        .symbol = name,
        .signature = signature,
        .func_ptr = @ptrCast(@constCast(&struct {
            fn call(env: Env, slots: [*]u64) callconv(.c) void {
                const g = current orelse return c.wasm_runtime_set_exception(c.wasm_runtime_get_module_inst(env), "no gom4z here");
                // While an instance starts, WAMR runs it in one of its own.
                const outer = g.env;
                g.env = env;
                defer g.env = outer;
                f(g, slots);
            }
        }.call)),
    };
}

fn made(g: *Gom, slots: [*]u64) void {
    g.made(slots) catch |e| g.stop("{t}", .{e});
}
fn limit(g: *Gom, slots: [*]u64) void {
    g.limit = .{ .field = @truncate(slots[0]), .max = @as(u32, @truncate(slots[1])) != 0 };
}

const Val = enum { i32, i64, f32, f64 };

fn getter(comptime v: Val) fn (*Gom, [*]u64) void {
    return struct {
        fn f(g: *Gom, slots: [*]u64) void {
            const x, const bytes = g.get(slots) orelse return;
            slots[0] = switch (x.holds) {
                .quantity => |own| @bitCast(std.mem.bytesToValue(Quantity, bytes).in(own) catch |e| return g.stop("{s}: {t}", .{ x.name, e })),
                .ref => if (std.mem.bytesToValue(gom4z.RefSlot, bytes).get()) |o| g.addressOf(o).? else 0,
                .object => std.mem.bytesToValue(u32, bytes),
                .number => |n| switch (n) {
                    .bool => bytes[0],
                    inline else => |t| blk: {
                        const T = Zig(t);
                        const y = std.mem.bytesToValue(T, bytes);
                        break :blk switch (v) {
                            .f64 => @bitCast(if (T == f64) y else unreachable),
                            .f32 => if (T == f32) @as(u32, @bitCast(y)) else unreachable,
                            .i32, .i64 => if (@typeInfo(T) == .float) unreachable else if (@typeInfo(T).int.signedness == .signed) @bitCast(@as(i64, y)) else y,
                        };
                    },
                },
            };
        }
    }.f;
}

fn setter(comptime v: Val) fn (*Gom, [*]u64) void {
    return struct {
        fn f(g: *Gom, slots: [*]u64) void {
            const x = &g.fields[@as(u32, @truncate(slots[1]))];
            switch (x.holds) {
                .quantity => |own| g.put(slots, &raw(.{ .v = @bitCast(slots[2]), .unit = own })),
                .ref => {
                    const at: u32 = @truncate(slots[2]);
                    var slot: gom4z.RefSlot = undefined;
                    slot.set(if (at == 0) null else g.objectAt(at) orelse return);
                    g.put(slots, std.mem.asBytes(&slot));
                },
                .object => g.put(slots, std.mem.asBytes(&slots[2])[0..4]),
                // Little-endian, as Wasm is.
                .number => |n| switch (n) {
                    .bool => g.put(slots, &.{@intFromBool(@as(u32, @truncate(slots[2])) != 0)}),
                    inline else => |t| g.put(slots, std.mem.asBytes(&slots[2])[0..@sizeOf(Zig(t))]),
                },
            }
            _ = v;
        }
    }.f;
}

/// As a field holds it, nothing left undefined after it: values are
/// compared by their bytes.
fn raw(q: Quantity) [16]u8 {
    var out: [16]u8 = @splat(0);
    out[0..8].* = @bitCast(q.v);
    out[8..12].* = @bitCast(@backingInt(q.unit));
    return out;
}
