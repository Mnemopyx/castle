//! Classes marked `@gom` (Mnemopyx, 2026-12-22 and 2026-12-25; design:
//! https://claude.ai/artifact/SB74SXMKEJoh5jbqkF9w6R): their fields are the
//! host's, in gom4z's memory, and what `$prop`, `$state` and `$derived`
//! declare is followed by its reactive layer. None of it is AssemblyScript
//! of asc's: it is there for a program that imports from "gom4z", and no
//! other.
//!
//! A field is read and written by functions of its own, as asc has it
//! (`objects.fieldAccess`); for these classes those ask the host, by the
//! field's number. The object in Wasm's memory stands for the host's and
//! holds nothing. What a `$derived` is worked out by is a function the host
//! calls, exported as `gom:derive:<number>`.
//!
//! Quantities (`Length`) are AssemblyScript's own classes, in `gom4z.ts`;
//! only `*` and `/` need the compiler, as asc's operators take one type on
//! their right.

const std = @import("std");
const as = @import("assemblyscript");
const ir = @import("ir.zig");
const program = @import("program.zig");
const convert = @import("convert.zig");
const objects = @import("objects.zig");
const types = @import("types.zig");
const Converter = convert.Converter;
const Program = program.Program;
const Element = program.Element;
const Function = program.Function;
const Property = program.Property;
const Class = @import("class.zig").Class;
const Type = types.Type;
const Node = as.Node;
const Kind = as.Kind;
const Expr = ir.Expr;
const E = ir.Make.E;
const Error = std.mem.Allocator.Error;

pub const path = "~lib/gom4z";

/// What the host must know of a program's `@gom` classes.
pub const Description = struct {
    /// One a class extends is before it.
    classes: []const Described = &.{},

    pub const Described = struct {
        name: []const u8,
        /// With its file.
        full_name: []const u8,
        parent: ?u32,
        /// The host may make one: `gom:new:<its place>`, which takes 0.
        made: bool,
        /// Its own.
        fields: []const Field,
    };
    pub const Field = struct {
        name: []const u8,
        /// In the whole program.
        number: u32,
        type: Holds,
        role: Role,
    };
    pub const Role = enum { plain, state, prop, derived };
    pub const Number = enum { bool, i8, u8, i16, u16, i32, u32, i64, u64, f32, f64 };
    pub const Holds = union(enum) {
        number: Number,
        /// A quantity, by its name in gom4z: "Length".
        quantity: []const u8,
        /// One of the classes, or null.
        ref: u32,
        /// Any other object of the program's, by its address, or null.
        object,
    };
};

/// What was made so far of a program.
pub const Made = struct {
    classes: std.AutoArrayHashMapUnmanaged(*Class, bool) = .empty,
    fields: std.AutoArrayHashMapUnmanaged(*Property, void) = .empty,
    imports: std.StringHashMapUnmanaged(u32) = .empty,
    /// Of `fields`, how many have what works them out.
    done: usize = 0,
    /// What works out a derived field, while it is compiled.
    deriving: ?*const Function = null,
};

pub fn isGom(k: *const Class) bool {
    return k.prototype.what.class.gom;
}

// Runes

pub const Rune = struct { role: Description.Role, node: *const Node, args: []const *Node };

/// Which rune gives a field its value.
pub fn runeOf(p: *const Program, x: *const Element) ?Rune {
    const lib = p.gom orelse return null;
    var node = x.what.property.initializer() orelse return null;
    while (node.data == .parenthesized) node = node.data.parenthesized.expression;
    if (node.data != .call or node.data.call.callee.data != .identifier) return null;
    const e = x.parent.?.lookup(node.data.call.callee.data.identifier.text) orelse return null;
    if (e.file != lib) return null;
    const role: Description.Role = if (std.mem.eql(u8, e.name, "$prop")) .prop else if (std.mem.eql(u8, e.name, "$state")) .state else if (std.mem.eql(u8, e.name, "$derived")) .derived else return null;
    return .{ .role = role, .node = node, .args = node.data.call.arguments };
}

fn roleOf(c: *const Converter, x: *const Property) Description.Role {
    return if (runeOf(c.p, x.element)) |r| r.role else .plain;
}

/// A rune where none can be.
pub fn misplaced(c: *Converter, node: *const Node, name: []const u8) E {
    return c.fail(.gom_rune_misplaced, node.range, &.{name});
}

pub fn isDerived(c: *const Converter, x: *const Property) bool {
    const k = x.element.class() orelse return false;
    return isGom(k) and roleOf(c, x) == .derived;
}

/// The first value of a field of a new object, `this`; whether that was all.
pub fn initialize(c: *Converter, k: *const Class, x: *Property, this: u32, out: *ir.Make.List) Error!bool {
    if (!isGom(k)) return false;
    const m = c.m;
    const rune = runeOf(c.p, x.element) orelse return false;
    const most: usize = if (rune.role == .prop) 3 else 1;
    if (rune.args.len == 0 or rune.args.len > most) {
        c.report(if (most > 1) .expected_at_least_arguments_but_got else .expected_arguments_but_got, rune.node.range, &.{ "1", try c.count(rune.args.len) });
        return true;
    }
    if (rune.role == .derived) return true;
    const n = try fieldIndex(c, x);
    // The limits first, so that the value is held to them.
    for (rune.args[1..], 0..) |a, which| {
        try out.append(c.a, try m.call(try import(c, "limit", &.{ .i32, .i32 }, null), &.{ try m.int(@intCast(n)), try m.int(@intCast(which)) }));
        try out.append(c.a, try c.callOf(x.setter.?, &.{ try m.get(this), try c.expression(a, x.type, convert.implicitly) }, x.element.node.?, true));
    }
    try out.append(c.a, try c.callOf(x.setter.?, &.{ try m.get(this), try c.expression(rune.args[0], x.type, convert.implicitly) }, x.element.node.?, true));
    return true;
}

// Classes and fields

fn import(c: *Converter, name: []const u8, params: []const ir.Val, result: ?ir.Val) Error!ir.Callee {
    const got = try c.gom.imports.getOrPut(c.a, name);
    if (!got.found_existing) {
        got.value_ptr.* = @intCast(c.imports.items.len);
        try c.imports.append(c.a, .{ .from = .{ .module = "gom", .name = name }, .params = try c.a.dupe(ir.Val, params), .result = result });
    }
    return .{ .host = got.value_ptr.* };
}

fn classIndex(c: *Converter, k: *Class) Error!u32 {
    if (c.gom.classes.getIndex(k)) |i| return @intCast(i);
    if (k.base) |b| if (isGom(b)) {
        _ = try classIndex(c, b);
    };
    try c.gom.classes.put(c.a, k, false);
    const i: u32 = @intCast(c.gom.classes.count() - 1);
    var own: objects.Own = .{ .k = k };
    while (own.next()) |x| {
        if (k.base) |b| if (b.field(x.element.name) != null)
            try c.p.report(x.element.file, .gom_field_declared_already, x.element.node.?.range, &.{ x.element.name, b.self.name });
        try c.gom.fields.put(c.a, x, {});
    }
    return i;
}

fn fieldIndex(c: *Converter, x: *Property) Error!u32 {
    _ = try classIndex(c, x.element.class().?);
    return @intCast(c.gom.fields.getIndex(x).?);
}

/// A quantity's class, not `Quantity` itself.
pub fn quantity(p: *const Program, t: Type) ?*Class {
    const lib = p.gom orelse return null;
    const k = t.class() orelse return null;
    return if (k.prototype.file == lib and !k.prototype.flags.abstract) k else null;
}

/// The host makes its half of a new object of `k`.
pub fn allocated(c: *Converter, k: *Class, this: *const Expr) E {
    return c.m.call(try import(c, "made", &.{ .i32, .i32 }, null), &.{ this, try c.m.int(@intCast(try classIndex(c, k))) });
}

/// What the getter or setter `f` of a field does.
pub fn access(c: *Converter, f: *Function, x: *Property) E {
    const m = c.m;
    const t = x.type;
    const n = try m.int(@intCast(try fieldIndex(c, x)));
    const this = try m.get(0);
    if (quantity(c.p, t)) |q| if (!t.isNullable()) {
        const value = q.field("value").?.offset.?;
        const unit = q.field("unit").?.offset.?;
        if (!f.element.flags.get)
            return m.call(try import(c, "set_quantity", &.{ .i32, .i32, .f64, .i32 }, null), &.{ this, n, try m.load(.f64, try m.get(1), value), try m.load(.i32, try m.get(1), unit) });
        const make = try objects.constructor(c, q, f.node.name);
        return m.e(.{ .ret = try c.callOf(make, &.{
            try m.int(0),
            try m.call(try import(c, "get_f64", &.{ .i32, .i32 }, .f64), &.{ this, n }),
            try m.call(try import(c, "get_unit", &.{ .i32, .i32 }, .i32), &.{ this, n }),
        }, f.node.name, false) });
    };
    const v = t.val();
    if (!f.element.flags.get) return m.call(try import(c, switch (v) {
        inline else => |w| "set_" ++ @tagName(w),
    }, &.{ .i32, .i32, v }, null), &.{ this, n, try m.get(1) });
    var y = try m.call(try import(c, switch (v) {
        inline else => |w| "get_" ++ @tagName(w),
    }, &.{ .i32, .i32 }, v), &.{ this, n });
    if (t.isReference() and !t.isNullable()) y = try objects.nonnull(c, y, t, f.node.name);
    return m.e(.{ .ret = y });
}

/// Those `file` exports that can be made without arguments: the program's
/// own statements need not make any.
pub fn exported(c: *Converter, file: *const program.File) Error!void {
    if (c.p.gom == null) return;
    for (file.exports.values()) |e| {
        if (e.what != .class or !e.what.class.gom or e.what.class.generic() or e.flags.abstract) continue;
        const k = try c.p.resolver.class(e, null, .empty, true) orelse continue;
        const outer = c.file;
        defer c.file = outer;
        c.file = e.file;
        const f = try objects.constructor(c, k, e.node.?);
        try objects.checkFields(c, k);
        const i = try classIndex(c, k);
        if (f.signature.params.len > 0 or f.state != .compiled) continue;
        c.gom.classes.values()[i] = true;
        try c.exports.put(c.a, try std.fmt.allocPrint(c.a, "gom:new:{d}", .{i}), .{ .func = f.index.? });
    }
}

/// What works out each derived field there is, and those these need.
pub fn derive(c: *Converter) Error!void {
    while (c.gom.done < c.gom.fields.count()) : (c.gom.done += 1) {
        const n = c.gom.done;
        const x = c.gom.fields.keys()[n];
        const rune = runeOf(c.p, x.element) orelse continue;
        if (rune.role != .derived or rune.args.len != 1) continue;
        const k = x.element.class().?;
        const r = &c.p.resolver;
        const none = try c.p.omitted(rune.node.range);
        const e = try c.a.create(Element);
        e.* = .{
            .node = x.element.node,
            .name = try std.fmt.allocPrint(c.a, "derive:{s}", .{x.element.name}),
            .parent = &k.self,
            .file = k.prototype.file,
            .flags = .{ .instance = true },
            .what = .{ .function = try c.p.prototype(try c.p.synthetic(@constCast(x.element.node.?), .{ .instance = true }, &.{}, &.{}, none, rune.node.range)) },
        };
        const f = try r.newFunction(e, null, try k.given.clone(c.a), try r.signature(&.{}, .void, k.asType(), 0, false), "");
        try c.begin(f);
        const outer = c.enter(f);
        const before = c.gom.deriving;
        c.gom.deriving = f;
        const value = try c.expression(rune.args[0], x.type, convert.implicitly);
        const set = try c.callOf(x.setter.?, &.{ try c.m.get(0), value }, x.element.node.?, true);
        c.gom.deriving = before;
        try c.leave(f, outer, try c.m.list(&.{set}));
        try c.exports.put(c.a, try std.fmt.allocPrint(c.a, "gom:derive:{d}", .{n}), .{ .func = f.index.? });
    }
}

/// What the host keeps of the program's objects needs these.
pub fn runtime(c: *Converter) Error!void {
    if (c.gom.classes.count() == 0) return;
    for ([_][]const u8{ "__new", "__pin", "__unpin" }) |name|
        try c.exportOne(name, (try c.p.global(name)).?);
}

pub fn describe(c: *Converter) Error!Description {
    const a = c.a;
    const all = c.gom.classes.keys();
    // Those that fields name may be new; none has a derived field.
    var i: usize = 0;
    while (i < c.gom.fields.count()) : (i += 1) _ = try holds(c, c.gom.fields.keys()[i].type);
    const out = try a.alloc(Description.Described, all.len);
    for (all, c.gom.classes.values(), out) |k, made, *d| {
        var fields: std.ArrayList(Description.Field) = .empty;
        var own: objects.Own = .{ .k = k };
        while (own.next()) |x| try fields.append(a, .{
            .name = x.element.name,
            .number = @intCast(c.gom.fields.getIndex(x).?),
            .type = try holds(c, x.type),
            .role = roleOf(c, x),
        });
        d.* = .{
            .name = k.self.name,
            .full_name = try k.self.internalName(a),
            .parent = if (k.base) |b| if (isGom(b)) @intCast(c.gom.classes.getIndex(b).?) else null else null,
            .made = made,
            .fields = fields.items,
        };
    }
    return .{ .classes = out };
}

fn holds(c: *Converter, t: Type) Error!Description.Holds {
    if (quantity(c.p, t)) |q| if (!t.isNullable()) return .{ .quantity = q.self.name };
    if (t.class()) |k| if (isGom(k)) return .{ .ref = try classIndex(c, k) };
    if (t.isReference()) return .object;
    return .{ .number = switch (t) {
        .isize => .i32,
        .usize => .u32,
        else => std.meta.stringToEnum(Description.Number, @tagName(t)).?,
    } };
}

// `*` and `/` of quantities

/// What they are made of: length, angle.
const Dim = [2]i8;
const dims = std.StaticStringMap(Dim).initComptime(.{
    .{ "Length", Dim{ 1, 0 } },
    .{ "Area", Dim{ 2, 0 } },
    .{ "Volume", Dim{ 3, 0 } },
    .{ "Angle", Dim{ 0, 1 } },
});

const Product = struct { f: []const u8, given: Type, result: Type };

/// How `x * y` (or `x / y`) is worked out where either is a quantity:
/// null: neither is; an error: these do not go together.
fn productOf(p: *Program, op: Kind, x: Type, y: Type) (Error || error{NoProduct})!?Product {
    const times = switch (op) {
        .@"*", .@"*=" => true,
        .@"/", .@"/=" => false,
        else => return null,
    };
    const q = quantity(p, x);
    const r = quantity(p, y);
    if (q == null and r == null) return null;
    if (x.isNullable() or y.isNullable()) return error.NoProduct;
    if (r == null) return if (y.isNumber()) .{ .f = if (times) "scaled" else "divided", .given = x, .result = x } else error.NoProduct;
    if (q == null) return if (x.isNumber() and times) .{ .f = "times", .given = y, .result = y } else error.NoProduct;
    if (q == r and !times) return .{ .f = "ratio", .given = x, .result = .f64 };
    const a = dims.get(q.?.self.name) orelse return error.NoProduct;
    const b = dims.get(r.?.self.name) orelse return error.NoProduct;
    const sign: i8 = if (times) 1 else -1;
    const d: Dim = .{ a[0] + sign * b[0], a[1] + sign * b[1] };
    for (dims.keys(), dims.values()) |name, of| if (std.meta.eql(of, d)) {
        const k = (try p.resolver.class(p.gom.?.element.member(name).?, null, .empty, true)).?;
        return .{ .f = if (times) "product" else "quotient", .given = k.asType(), .result = k.asType() };
    };
    return error.NoProduct;
}

/// Its type, for `Resolver`; null: neither is a quantity.
pub fn productType(p: *Program, op: Kind, x: Type, y: Type) Error!??Type {
    const made = productOf(p, op, x, y) catch |e| switch (e) {
        error.NoProduct => return @as(?Type, null),
        error.OutOfMemory => return error.OutOfMemory,
    } orelse return null;
    return made.result;
}

/// The product, its left operand compiled already; null: neither is a
/// quantity.
pub fn product(c: *Converter, node: *const Node, op: Kind, left: *const Expr, x: Type, right: *const Node) Error!?*const Expr {
    if (c.p.gom == null or (op != .@"*" and op != .@"/" and op != .@"*=" and op != .@"/=")) return null;
    const r = &c.p.resolver;
    if (quantity(c.p, x) == null and (x.isReference() or quantity(c.p, try r.expression(right, c.flow, .auto, false) orelse return null) == null)) return null;
    const z = try c.expression(right, .auto, .{});
    const y = c.type;
    const made = productOf(c.p, op, x, y) catch |e| switch (e) {
        error.NoProduct => return try c.fail(.operator_cannot_be_applied_to_types_and, node.range, &.{ @tagName(op), x.text(), y.text() }),
        error.OutOfMemory => return error.OutOfMemory,
    };
    const f = (try r.function(c.p.gom.?.element.members.get(made.?.f).?, &.{made.?.given}, .empty, true)).?;
    const s = f.signature;
    return try c.callOf(f, &.{
        try c.converted(left, x, s.params[0], false, node),
        try c.converted(z, y, s.params[1], false, right),
    }, node, false);
}
