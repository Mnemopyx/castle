//! Units of numbers (Mnemopyx, 2026-12-25; design:
//! https://claude.ai/artifact/SB74SXMKEJoh5jbqkF9w6R, "Units"). A unit is
//! an annotation on a number's type, `f64<mm>`, that is gone once the
//! program is compiled: nothing converts a number by itself. It is there
//! for programs that import from "gom4z", and no others.
//!
//! What a unit is worth comes from gom4z's table, by the name it is declared
//! with (`@unit declare const mm: f64`), or from the program
//! (`@unit const hand = 4 * inch`). `Mul<U, V>` and `Div<U, V>` are kept as
//! powers of units, so that mm·s is s·mm and an area by a length a length.
//! What operators do with units is not here: their versions say
//! (`gom4z.ts`, `dispatch.zig`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const gom4z = @import("gom4z");
const as = @import("assemblyscript");
const types = @import("types.zig");
const program = @import("program.zig");
const Type = types.Type;
const Element = program.Element;
const Resolver = @import("resolve.zig").Resolver;
const Node = as.Node;
const Dim = gom4z.units.Dim;
const Error = Allocator.Error;

/// A unit with a name.
pub const Base = struct {
    /// As the program has it.
    name: []const u8,
    /// Its own among all.
    key: []const u8,
    /// gom4z's; null: the program declares it.
    symbol: ?[]const u8,
    /// One of it in coherent SI.
    size: f64,
    dim: Dim,
    /// Where the program declares it.
    file: ?*program.File = null,
    /// Its declaration, gom4z's too.
    element: ?*const Element = null,
};

pub const Unit = struct {
    /// In the order of their names; none is to the power 0.
    factors: []const Factor,

    pub const Factor = struct { of: *const Base, power: i8 };

    pub fn dim(u: Unit) Dim {
        var d: Dim = .none;
        for (u.factors) |f| d = d.plus(f.of.dim.times(f.power));
        return d;
    }
    /// One of it in coherent SI.
    pub fn size(u: Unit) f64 {
        var over: f64 = 1;
        var under: f64 = 1;
        for (u.factors) |f| for (0..@abs(f.power)) |_| {
            if (f.power > 0) over *= f.of.size else under *= f.of.size;
        };
        return over / under;
    }

    /// As gom4z writes it: "mm²", "mm/s", "1/mm".
    pub fn symbol(u: Unit, a: Allocator) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var under: usize = 0;
        for (u.factors) |f| if (f.power > 0) {
            if (out.items.len > 0) try out.appendSlice(a, "·");
            try out.appendSlice(a, f.of.symbol orelse f.of.name);
            try writePower(&out, a, @abs(f.power));
        } else {
            under += 1;
        };
        if (under == 0) return out.items;
        if (out.items.len == 0) try out.append(a, '1');
        try out.append(a, '/');
        if (under > 1) try out.append(a, '(');
        var first = true;
        for (u.factors) |f| if (f.power < 0) {
            if (!first) try out.appendSlice(a, "·");
            first = false;
            try out.appendSlice(a, f.of.symbol orelse f.of.name);
            try writePower(&out, a, @abs(f.power));
        };
        if (under > 1) try out.append(a, ')');
        return out.items;
    }
};

const powers = [_][]const u8{ "⁰", "¹", "²", "³", "⁴", "⁵", "⁶", "⁷", "⁸", "⁹" };
fn writePower(out: *std.ArrayList(u8), a: Allocator, n: u8) Error!void {
    if (n == 1) return;
    if (n >= 10) try out.appendSlice(a, powers[n / 10]);
    try out.appendSlice(a, powers[n % 10]);
}

/// The units and numbers with units a program has: there is one of each.
pub const Units = struct {
    bases: std.StringHashMapUnmanaged(*Base) = .empty,
    made: std.StringHashMapUnmanaged(Type) = .empty,
    numbers: std.AutoHashMapUnmanaged(struct { Type, Type }, Type) = .empty,
};

/// `Mul<mm, mm>`, `Div<mm, s>`, `Div<one, s>`: so it can be written.
fn text(a: Allocator, factors: []const Unit.Factor, key: bool) Error![]const u8 {
    var over: ?[]const u8 = null;
    var under: ?[]const u8 = null;
    for (factors) |f| for (0..@abs(f.power)) |_| {
        const to = if (f.power > 0) &over else &under;
        const name = if (key) f.of.key else f.of.name;
        to.* = if (to.*) |before| try std.fmt.allocPrint(a, "Mul<{s}, {s}>", .{ before, name }) else name;
    };
    const x = over orelse "one";
    return if (under) |y| std.fmt.allocPrint(a, "Div<{s}, {s}>", .{ x, y }) else x;
}

fn ahead(_: void, x: Unit.Factor, y: Unit.Factor) bool {
    return switch (std.mem.order(u8, x.of.name, y.of.name)) {
        .lt => true,
        .gt => false,
        .eq => std.mem.lessThan(u8, x.of.key, y.of.key),
    };
}

fn refTo(r: *Resolver, to: @FieldType(types.Ref, "to"), name: []const u8, key: []const u8) Error!Type {
    const ref = try r.a.create(types.Ref);
    ref.* = .{ .to = to, .names = .{ .text = name, .nullable = name, .key = key, .nullable_key = key } };
    return .of(ref);
}

/// The unit with these factors, which this may put in order.
fn of(r: *Resolver, factors: []Unit.Factor) Error!Type {
    std.mem.sort(Unit.Factor, factors, {}, ahead);
    const key = try text(r.a, factors, true);
    const got = try r.units.made.getOrPut(r.a, key);
    if (!got.found_existing) got.value_ptr.* = try refTo(r, .{ .unit = .{ .factors = factors } }, try text(r.a, factors, false), key);
    return got.value_ptr.*;
}

pub fn one(r: *Resolver) Error!Type {
    return of(r, &.{});
}

/// `x` by `y`, or divided by it.
pub fn product(r: *Resolver, x: Type, y: Type, divide: bool) Error!Type {
    var out: std.ArrayList(Unit.Factor) = .empty;
    try out.appendSlice(r.a, x.asUnit().?.factors);
    for (y.asUnit().?.factors) |f| {
        const power = if (divide) -f.power else f.power;
        for (out.items, 0..) |*g, i| {
            if (g.of != f.of) continue;
            g.power +|= power;
            if (g.power == 0) _ = out.swapRemove(i);
            break;
        } else try out.append(r.a, .{ .of = f.of, .power = power });
    }
    return of(r, out.items);
}

/// What by itself makes `u`; null: nothing does.
pub fn root(r: *Resolver, u: Type) Error!?Type {
    const factors = try r.a.dupe(Unit.Factor, u.asUnit().?.factors);
    for (factors) |*f| {
        if (@rem(f.power, 2) != 0) return null;
        f.power = @divExact(f.power, 2);
    }
    return try of(r, factors);
}

/// The number `n` with the unit `u`.
pub fn numberOf(r: *Resolver, n: Type, u: Type) Error!Type {
    if (u.asUnit().?.factors.len == 0) return n;
    const got = try r.units.numbers.getOrPut(r.a, .{ n, u });
    if (!got.found_existing) got.value_ptr.* = try refTo(
        r,
        .{ .number = .{ .plain = n, .unit = u } },
        try std.fmt.allocPrint(r.a, "{s}<{s}>", .{ n.text(), u.text() }),
        try std.fmt.allocPrint(r.a, "{s}<{s}>", .{ n.key(), u.key() }),
    );
    return got.value_ptr.*;
}

fn based(r: *Resolver, x: Base) Error!Type {
    const got = try r.units.bases.getOrPut(r.a, x.key);
    if (!got.found_existing) {
        got.value_ptr.* = try r.a.create(Base);
        got.value_ptr.*.* = x;
    }
    return of(r, try r.a.dupe(Unit.Factor, &.{.{ .of = got.value_ptr.*, .power = 1 }}));
}

/// One that is none of the program's, to stand for any.
pub fn any(r: *Resolver, i: usize) Error!Type {
    const name = try std.fmt.allocPrint(r.a, "?{d}", .{i});
    return based(r, .{ .name = name, .key = name, .symbol = null, .size = 1, .dim = .none });
}

/// What `e`, marked `@unit`, declares.
pub fn declared(r: *Resolver, e: *Element) Error!?Type {
    const alias = &e.shadow.?.what.alias;
    if (alias.type) |t| return t;
    const p = r.p();
    const g = &e.what.global;
    const i = g.initializer orelse {
        const x = gom4z.units.bySymbol(e.name) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            try p.report(e.file, .unit_unknown, e.node.?.range, &.{e.name});
            return null;
        };
        const d = x.def();
        if (d.offset != 0) {
            try p.report(e.file, .unit_with_offset, e.node.?.range, &.{e.name});
            return null;
        }
        alias.type = try based(r, .{ .name = e.name, .key = d.symbol, .symbol = d.symbol, .size = d.factor, .dim = d.dim, .element = e });
        return alias.type;
    };
    const worth = try worthOf(r, i, e.parent.?) orelse return null;
    const size = worth.value * worth.unit.asUnit().?.size();
    if (!(size > 0) or std.math.isInf(size)) {
        try p.report(e.file, .unit_not_known, i.range, &.{});
        return null;
    }
    alias.type = try based(r, .{ .name = e.name, .key = try e.internalName(r.a), .symbol = null, .size = size, .dim = worth.unit.asUnit().?.dim(), .file = e.file, .element = e });
    return alias.type;
}

const Worth = struct { value: f64, unit: Type };

/// A number, maybe with a unit, known without running anything. Null: it is
/// not, reported.
fn worthOf(r: *Resolver, node: *const Node, scope: *const Element) Error!?Worth {
    if (!r.busy.contains(node)) {
        try r.busy.put(r.a, node, {});
        defer _ = r.busy.remove(node);
        switch (node.data) {
            .parenthesized => |x| return worthOf(r, x.expression, scope),
            .integer => |v| return .{ .value = @floatFromInt(v), .unit = try one(r) },
            .float => |v| return .{ .value = v, .unit = try one(r) },
            .binary => |b| if (b.operator == .@"*" or b.operator == .@"/") {
                const x = try worthOf(r, b.left, scope) orelse return null;
                const y = try worthOf(r, b.right, scope) orelse return null;
                const divide = b.operator == .@"/";
                return .{ .value = if (divide) x.value / y.value else x.value * y.value, .unit = try product(r, x.unit, y.unit, divide) };
            },
            .identifier => |name| if (try r.p().lookup(scope, name.text)) |e| if (e.what == .global) {
                if (e.what.global.unit) return .{ .value = 1, .unit = try declared(r, e) orelse return null };
                if (e.what.global.constant) if (e.what.global.initializer) |i| return worthOf(r, i, e.parent.?);
            },
            .call => |c| if (c.callee.data == .identifier and c.arguments.len == 1) {
                const x = try worthOf(r, c.callee, scope) orelse return null;
                const y = try worthOf(r, c.arguments[0], scope) orelse return null;
                if (y.unit.asUnit().?.factors.len == 0) return .{ .value = x.value * y.value, .unit = x.unit };
            },
            else => {},
        }
    }
    try r.p().report(scope.file, .unit_not_known, node.range, &.{});
    return null;
}

test "units: as they are written" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const mm: Base = .{ .name = "mm", .key = "mm", .symbol = "mm", .size = 1e-3, .dim = .{ .m = 1 } };
    const s: Base = .{ .name = "s", .key = "s", .symbol = "s", .size = 1, .dim = .{ .s = 1 } };
    for ([_]struct { []const Unit.Factor, []const u8, []const u8 }{
        .{ &.{.{ .of = &mm, .power = 2 }}, "Mul<mm, mm>", "mm²" },
        .{ &.{ .{ .of = &mm, .power = 1 }, .{ .of = &s, .power = -2 } }, "Div<mm, Mul<s, s>>", "mm/s²" },
        .{ &.{.{ .of = &s, .power = -1 }}, "Div<one, s>", "1/s" },
        .{ &.{ .{ .of = &mm, .power = -1 }, .{ .of = &s, .power = -1 } }, "Div<one, Mul<mm, s>>", "1/(mm·s)" },
    }) |x| {
        try std.testing.expectEqualStrings(x[1], try text(a, x[0], false));
        try std.testing.expectEqualStrings(x[2], try (Unit{ .factors = x[0] }).symbol(a));
    }
}
