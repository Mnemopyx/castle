//! Classes marked `@reflect` (Mnemopyx, 2026-12-22 and 2026-12-25; design:
//! https://claude.ai/artifact/SB74SXMKEJoh5jbqkF9w6R): their fields are the
//! host's, in gom4z's memory, where one of them is declared with `$prop`,
//! `$state` or `$derived`, which its reactive layer follows, or the class
//! extends one like that. The tag alone moves nothing: such a class is known
//! to others (`library.zig`), its fields where any class has them. None of it
//! is AssemblyScript of asc's: it is there for a program that imports from
//! "gom4z", and no other.
//!
//! A field is read and written by functions of its own, as asc has it
//! (`objects.fieldAccess`); for these classes those ask the host, by the
//! field's number. The object in Wasm's memory stands for the host's and
//! holds nothing. What a `$derived` is worked out by is a function the host
//! calls, exported as `gom:derive:<number>`.
//!
//! A field with a unit (`f64<mm>`) is a quantity there, a number and the unit
//! it was given in; the program reads and writes the number in the unit it
//! is declared with. One of a point, a direction or a transform is that
//! value itself, laid out there as here (`gom4z.ts`): the program is given a
//! copy.

const std = @import("std");
const as = @import("assemblyscript");
const ir = @import("ir.zig");
const program = @import("program.zig");
const convert = @import("convert.zig");
const objects = @import("objects.zig");
const types = @import("types.zig");
const Unit = @import("units.zig").Unit;
const Converter = convert.Converter;
const Program = program.Program;
const Element = program.Element;
const Function = program.Function;
const Property = program.Property;
const Class = @import("class.zig").Class;
const Type = types.Type;
const Node = as.Node;
const Expr = ir.Expr;
const E = ir.Make.E;
const Error = std.mem.Allocator.Error;

pub const path = "~lib/gom4z";

/// What the host must know of a program's `@reflect` classes.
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
        /// Its own, where the host has them.
        fields: []const Field,
        /// All its own, for `typeInfo`; empty where the program never asks.
        told: []const Told = &.{},
        kind: enum { class, abstract, interface } = .class,
        /// Its fields are in the program's memory.
        plain: bool = false,
    };
    /// A field as type information has it.
    pub const Told = struct {
        name: []const u8,
        /// Its type as it is written; its unit's symbol, or "".
        said: []const u8,
        unit: []const u8,
        role: Role,
        /// In the program's memory, from the object's start.
        offset: u32,
        /// One of the classes, or a number.
        of: union(enum) { class: u32, number: Number, other },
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
        /// A quantity: an f64 in this unit.
        quantity: *const Unit,
        /// One of the classes, or null.
        ref: u32,
        /// Any other object of the program's, by its address, or null; its
        /// class, with its file ("": of none).
        object: []const u8,
        /// A point, a direction or a transform.
        value: struct { of: Value, class: u32 },
    };
    /// gom4z's, by the names both have.
    pub const Value = enum { Point2, Point3, Direction2, Direction3, Transform2, Transform3 };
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

pub fn isTagged(k: *const Class) bool {
    return k.prototype.what.class.gom;
}

/// Whether the fields it declares are the host's.
pub fn isHosted(p: *const Program, k: *const Class) bool {
    return hosted(p, k.prototype);
}

fn hosted(p: *const Program, e: *Element) bool {
    const c = &e.what.class;
    if (c.hosted) |h| return h;
    const h = c.gom and p.gom != null and for (c.members.values()) |m| {
        if (m.what == .property and runeOf(p, m) != null) break true;
    } else if (c.base) |b| hosted(p, b) else false;
    c.hosted = h;
    return h;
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

/// What a program may ask of a type while compiling; null: `name` is none.
pub fn ask(c: *Converter, node: *const Node, name: []const u8) Error!?*const Expr {
    const m = c.m;
    const what = std.meta.stringToEnum(enum { hasUnit, sameKind, scaleOf, symbolOf, typeNumber, typeCount, typeLoad }, name) orelse return null;
    const s = node.data.call;
    if (what == .typeLoad) return try loadInfo(c, node);
    c.type = switch (what) {
        .hasUnit, .sameKind => .bool,
        .scaleOf => .f64,
        .symbolOf => try c.p.resolver.string(),
        .typeNumber, .typeCount => .u32,
        .typeLoad => unreachable,
    };
    const t = c.type;
    const n: usize = if (what == .sameKind) 2 else if (what == .typeCount) 0 else 1;
    const given = s.type_arguments orelse &.{};
    if (given.len != n or s.arguments.len > 0) return try c.fail(
        if (given.len != n) .expected_type_arguments_but_got else .expected_arguments_but_got,
        node.range,
        &.{ try c.count(if (given.len != n) n else 0), try c.count(if (given.len != n) given.len else s.arguments.len) },
    );
    if (what == .typeCount) return try m.call(try import(c, "types", &.{}, .i32), &.{});
    if (what == .typeNumber) {
        const of = try c.p.resolver.anyType(given[0], c.flow, c.flow.source.scope, c.flow.source.given, true) orelse return try c.trap();
        const k = of.class() orelse return try c.fail(.type_not_known, node.range, &.{of.text()});
        if (!isTagged(k)) return try c.fail(.type_not_known, node.range, &.{of.text()});
        return try m.call(try import(c, "type", &.{.i32}, .i32), &.{try m.int(@intCast(try classIndex(c, k) + c.p.shift().gom_class))});
    }
    var units: [2]Unit = undefined;
    for (given, units[0..n]) |x, *u| {
        const of = try c.p.resolver.anyType(x, c.flow, c.flow.source.scope, c.flow.source.given, true) orelse return try c.trap();
        u.* = (of.asUnit() orelse if (of.unit()) |own| own.asUnit().? else &Unit{ .factors = &.{} }).*;
    }
    const u = units[0];
    switch (what) {
        .hasUnit => return try m.int(@intFromBool(u.factors.len > 0)),
        .sameKind => return try m.int(@intFromBool(u.dim().eql(units[1].dim()))),
        .scaleOf => return try m.num(u.size()),
        .symbolOf => {
            const x = try objects.staticString(c, try u.symbol(c.a));
            c.type = t;
            return x;
        },
        .typeNumber, .typeCount, .typeLoad => unreachable,
    }
}

/// `typeLoad<T>(at)`: a number there in the type information. There is
/// nothing that stores one.
fn loadInfo(c: *Converter, node: *const Node) E {
    const s = node.data.call;
    const t = try c.p.resolver.anyType(s.type_arguments.?[0], c.flow, c.flow.source.scope, c.flow.source.given, true) orelse return c.trap();
    const at = try c.expression(s.arguments[0], .u32, convert.implicitly);
    c.type = t;
    const bytes = t.bytes();
    return c.m.e(.{ .load = .{ .type = t.val(), .at = at, .offset = 0, .bytes = if (bytes < 4) bytes else null, .signed = t.isSigned(), .types = true } });
}

pub fn isDerived(c: *const Converter, x: *const Property) bool {
    const k = x.element.class() orelse return false;
    return isHosted(c.p, k) and roleOf(c, x) == .derived;
}

/// The first value of a field of a new object, `this`; whether that was all.
pub fn initialize(c: *Converter, k: *const Class, x: *Property, this: u32, out: *ir.Make.List) Error!bool {
    if (!isHosted(c.p, k)) return false;
    const m = c.m;
    const rune = runeOf(c.p, x.element) orelse return false;
    // No point or transform is the least or the most.
    const most: usize = if (rune.role == .prop and valueOf(c, x.type) == null) 3 else 1;
    if (rune.args.len == 0 or rune.args.len > most) {
        c.report(if (most > 1) .expected_at_least_arguments_but_got else .expected_arguments_but_got, rune.node.range, &.{ "1", try c.count(rune.args.len) });
        return true;
    }
    if (rune.role == .derived) return true;
    const n = try fieldIndex(c, x) + c.p.shift().gom_field;
    // The limits first, so that the value is held to them.
    for (rune.args[1..], 0..) |a, which| {
        try out.append(c.a, try m.call(try import(c, "limit", &.{ .i32, .i32 }, null), &.{ try m.int(@intCast(n)), try m.int(@intCast(which)) }));
        try out.append(c.a, try c.callOf(x.setter.?, &.{ try m.get(this), try c.expression(a, x.type, convert.implicitly) }, x.element.node.?, true));
    }
    try out.append(c.a, try c.callOf(x.setter.?, &.{ try m.get(this), try c.expression(rune.args[0], x.type, convert.implicitly) }, x.element.node.?, true));
    return true;
}

// Classes and fields

pub fn import(c: *Converter, name: []const u8, params: []const ir.Val, result: ?ir.Val) Error!ir.Callee {
    const got = try c.gom.imports.getOrPut(c.a, name);
    if (!got.found_existing) {
        got.value_ptr.* = @intCast(c.imports.items.len);
        try c.imports.append(c.a, .{ .from = .{ .module = "gom", .name = name }, .params = try c.a.dupe(ir.Val, params), .result = result });
    }
    return .{ .host = got.value_ptr.* };
}

pub fn classIndex(c: *Converter, k: *Class) Error!u32 {
    if (c.gom.classes.getIndex(k)) |i| return @intCast(i);
    // One whose own fields are the program's too, for its name.
    if (k.base) |b| if (isTagged(b)) {
        _ = try classIndex(c, b);
    };
    try c.gom.classes.put(c.a, k, false);
    const i: u32 = @intCast(c.gom.classes.count() - 1);
    if (!isHosted(c.p, k)) return i;
    var own: objects.Own = .{ .k = k };
    while (own.next()) |x| {
        if (k.base) |b| if (b.field(x.element.name) != null)
            try c.p.report(x.element.file, .gom_field_declared_already, x.element.node.?.range, &.{ x.element.name, b.self.name });
        try c.gom.fields.put(c.a, x, {});
    }
    return i;
}

pub fn fieldIndex(c: *Converter, x: *Property) Error!u32 {
    _ = try classIndex(c, x.element.class().?);
    return @intCast(c.gom.fields.getIndex(x).?);
}

/// The host makes its half of a new object of `k`.
pub fn allocated(c: *Converter, k: *Class, this: *const Expr) E {
    return c.m.call(try import(c, "made", &.{ .i32, .i32 }, null), &.{ this, try c.m.int(@intCast(try classIndex(c, k) + c.p.shift().gom_class)) });
}

/// What the getter or setter `f` of a field does.
pub fn access(c: *Converter, f: *Function, x: *Property) E {
    const m = c.m;
    const t = x.type;
    const n = try m.int(@intCast(try fieldIndex(c, x) + c.p.shift().gom_field));
    const this = try m.get(0);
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
        if (e.what != .class or !hosted(c.p, e) or e.what.class.generic() or e.flags.abstract) continue;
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
    // What a stopped function left on the stack is taken off it.
    try c.exportOne("__stack_pointer", (try c.p.global("__stack_pointer")).?);
}

pub fn describe(c: *Converter) Error!Description {
    const a = c.a;
    // Those that fields name may be new; none has a derived field.
    var i: usize = 0;
    while (i < c.gom.fields.count()) : (i += 1) _ = try holds(c, c.gom.fields.keys()[i].type);
    // As may those that `typeInfo` tells of.
    const asked = c.gom.imports.contains("type") or c.gom.imports.contains("types");
    var told: std.ArrayList([]const Description.Told) = .empty;
    if (asked) while (told.items.len < c.gom.classes.count()) try told.append(a, try tell(c, c.gom.classes.keys()[told.items.len]));
    const all = c.gom.classes.keys();
    const out = try a.alloc(Description.Described, all.len);
    for (all, c.gom.classes.values(), out, 0..) |k, made, *d, n| {
        var fields: std.ArrayList(Description.Field) = .empty;
        var own: objects.Own = .{ .k = k };
        if (isHosted(c.p, k)) while (own.next()) |x| try fields.append(a, .{
            .name = x.element.name,
            .number = @intCast(c.gom.fields.getIndex(x).?),
            .type = try holds(c, x.type),
            .role = roleOf(c, x),
        });
        d.* = .{
            .name = k.self.name,
            .full_name = try k.self.internalName(a),
            .parent = if (k.base) |b| if (isTagged(b)) @intCast(c.gom.classes.getIndex(b).?) else null else null,
            .made = made,
            .fields = fields.items,
            .told = if (asked) told.items[n] else &.{},
            .kind = if (k.isInterface()) .interface else if (k.prototype.flags.abstract) .abstract else .class,
            .plain = !isHosted(c.p, k),
        };
    }
    return .{ .classes = out };
}

fn tell(c: *Converter, k: *Class) Error![]const Description.Told {
    var all: std.ArrayList(Description.Told) = .empty;
    var own: objects.Own = .{ .k = k };
    const host = isHosted(c.p, k);
    while (own.next()) |x| {
        const t = x.type;
        try all.append(c.a, .{
            .name = x.element.name,
            .said = t.text(),
            .unit = if (t.unit()) |u| try u.asUnit().?.symbol(c.a) else "",
            .role = if (host) roleOf(c, x) else .plain,
            .offset = if (host) 0 else x.offset orelse 0,
            .of = if (t.class()) |of| if (isTagged(of)) .{ .class = try classIndex(c, of) } else .other else if (t.isReference()) .other else .{ .number = numberOf(t) },
        });
    }
    return all.items;
}

/// Which of gom4z's values a type is, if any. One that may be null is an
/// object like any other.
fn valueOf(c: *const Converter, t: Type) ?Description.Value {
    const k = t.class() orelse return null;
    if (t.isNullable() or k.prototype.file != c.p.gom) return null;
    return std.meta.stringToEnum(Description.Value, k.prototype.name);
}

fn holds(c: *Converter, t: Type) Error!Description.Holds {
    if (t.unit()) |u| if (t.plain() == .f64) return .{ .quantity = u.asUnit().? };
    if (t.class()) |k| if (isHosted(c.p, k)) return .{ .ref = try classIndex(c, k) };
    if (valueOf(c, t)) |v| return .{ .value = .{ .of = v, .class = t.class().?.id } };
    if (t.isReference()) return .{ .object = if (t.class()) |k| try k.self.internalName(c.a) else "" };
    return .{ .number = numberOf(t) };
}

fn numberOf(t: Type) Description.Number {
    return switch (t.plain()) {
        .isize => .i32,
        .usize => .u32,
        else => std.meta.stringToEnum(Description.Number, @tagName(t.plain())).?,
    };
}
