//! Which of several functions of one name a call is of, by the types of all
//! it is given (Mnemopyx, 2026-12-25; design:
//! https://claude.ai/artifact/SB74SXMKEJoh5jbqkF9w6R, "Dispatch"). A program
//! has such functions where it marks them `@multi`, and operators where it
//! writes them outside classes; others are compiled as asc does.
//!
//! A version can be called if each argument could be passed to it. Of two
//! that can, one is closer if no argument suits it worse and one suits it
//! better; the closest is called. That there is none, or that two suit
//! equally well, is a problem: nothing goes by the order they are written
//! in. It is all decided by declared types, while compiling, so where the
//! object given may turn out to be of a class for which there is a closer
//! version, the call is refused.

const std = @import("std");
const Allocator = std.mem.Allocator;
const as = @import("assemblyscript");
const program = @import("program.zig");
const classes = @import("class.zig");
const Type = @import("types.zig").Type;
const Resolver = @import("resolve.zig").Resolver;
const Flow = @import("flow.zig").Flow;
const Class = classes.Class;
const Operator = classes.Operator;
const Element = program.Element;
const File = program.File;
const Function = program.Function;
const Node = as.Node;
const Error = Allocator.Error;

pub const Version = struct {
    e: *Element,
    /// Of two that take the same, the one with less is meant: it hides the
    /// other.
    age: u32 = 0,
};

/// The functions `e` stands for.
pub fn versionsOf(a: Allocator, e: *Element) Error![]const Version {
    var out: std.ArrayList(Version) = .empty;
    try gather(a, e, 0, &out);
    return out.items;
}

fn gather(a: Allocator, e: *Element, age: u32, out: *std.ArrayList(Version)) Error!void {
    switch (e.what) {
        .function => {
            for (out.items) |x| if (x.e == e) return;
            try out.append(a, .{ .e = e, .age = age });
        },
        .multi => |m| {
            if (m.own) |o| try gather(a, o, age, out);
            for (m.others.items) |o| try gather(a, o.e, age + @intFromBool(o.older), out);
        },
        else => {},
    }
}

/// The function a call of `e`, which has versions, is of. Null: none,
/// reported if `says`.
pub fn call(r: *Resolver, node: *const Node, e: *Element, flow: *Flow, says: bool) Error!?*Function {
    const x = node.data.call;
    const all = try versionsOf(r.a, e);
    if (all.len == 1) return r.inferCall(node, all[0].e, flow, says);
    return switch (try pick(r, node, e.name, all, x.type_arguments, x.arguments, flow, says)) {
        .function => |f| f,
        else => null,
    };
}

/// The version `want`, a function's type, is for, or the only one.
pub fn wanted(r: *Resolver, e: *Element, want: Type) Error!?*Function {
    const all = try versionsOf(r.a, e);
    if (all.len == 1 and !all[0].e.what.function.generic()) return r.function(all[0].e, null, .empty, true);
    const s = want.signature() orelse return null;
    var found: ?struct { *Function, u32 } = null;
    for (all) |v| if (!v.e.what.function.generic()) {
        const f = try r.function(v.e, null, .empty, false) orelse continue;
        if (f.signature.assignable(s, false) and (found == null or v.age < found.?[1])) found = .{ f, v.age };
    };
    return if (found) |x| x[0] else null;
}

/// What `Math` has for numbers with units (`UnitMath` in gom4z.ts), where
/// `e`, which is called at `node`, is one of Math's and is given any.
pub fn unitMath(r: *Resolver, node: *const Node, e: *Element, flow: *Flow) Error!?*Function {
    const g = r.p().gom orelse return null;
    if (!e.file.library or !std.mem.eql(u8, e.file.path, "~lib/math")) return null;
    const own = (g.element.members.get("UnitMath") orelse return null).member(e.name) orelse return null;
    const x = node.data.call;
    if (!try anyUnit(r, x.arguments, flow)) return null;
    return switch (try pick(r, node, e.name, try versionsOf(r.a, own), null, x.arguments, flow, false)) {
        .function => |f| f,
        else => null,
    };
}

fn anyUnit(r: *Resolver, nodes: []const *Node, flow: *Flow) Error!bool {
    r.p().muted += 1;
    defer r.p().muted -= 1;
    for (nodes) |n| if (try argument(r, n, flow, .auto)) |t| if (t.unit() != null) return true;
    return false;
}

pub const Picked = union(enum) {
    /// None is for these: asc's own rules hold.
    none,
    /// Reported, if that was asked for.
    failed,
    function: *Function,
};

/// The operator for what stands at its sides.
pub fn operator(r: *Resolver, node: *const Node, op: Operator, sides: []const *const Node, flow: *Flow, says: bool) Error!Picked {
    const p = r.p();
    if (!p.extended) return .none;
    const written = try r.a.alloc(*Node, sides.len);
    for (sides, written) |x, *y| y.* = @constCast(x);
    var all: std.ArrayList(Version) = .empty;
    var units = false;
    {
        p.muted += 1;
        defer p.muted -= 1;
        var files: std.AutoArrayHashMapUnmanaged(*File, void) = .empty;
        var applies = false;
        for (written, 0..) |x, i| {
            const t = try argument(r, x, flow, .auto) orelse continue;
            if (t.class()) |c| {
                applies = true;
                var at: ?*Class = c;
                while (at) |k| : (at = k.base) {
                    try files.put(r.a, k.prototype.file, {});
                    for (k.interfaces.keys()) |f| try files.put(r.a, f.prototype.file, {});
                    for (k.prototype.what.class.versions.items) |v| if (v.op == op and (i == 0 or !v.e.flags.instance))
                        try gather(r.a, if (v.e.flags.instance) try r.boundTo(v.e, c) else v.e, 0, &all);
                }
            } else if (t.unit()) |u| {
                applies = true;
                units = true;
                try files.put(r.a, p.gom.?, {});
                for (u.asUnit().?.factors) |f| if (f.of.file) |own| try files.put(r.a, own, {});
            }
        }
        if (!applies) return .none;
        // At a prompt each statement is a file: what one says of types above
        // it holds from there on, and hides what was said before.
        if (!p.whole) {
            var age: u32 = 0;
            var i = p.files.count();
            while (i > 0) {
                i -= 1;
                const f = p.files.values()[i];
                if (f.element.outer == null) continue;
                for (f.operators.items) |o| if (o.op == op) try gather(r.a, o.e, age, &all);
                age += 1;
            }
        }
        try files.put(r.a, flow.source.scope.file, {});
        for (files.keys()) |f| for (f.operators.items) |o| if (o.op == op) try gather(r.a, o.e, 0, &all);
        if (all.items.len > 0) if (try argument(r, written[0], flow, .auto)) |t| if (try r.overload(t, op)) |f| try gather(r.a, f.element, 1, &all);
    }
    // What `-` does before a number is the same with a unit.
    const same = units and written.len == 1 and (op == .prefix_minus or op == .prefix_plus or op == .prefix_not);
    if (all.items.len == 0 and (same or !units)) return .none;
    const found = try pick(r, node, spelled(op), all.items, null, written, flow, says and units and !same);
    return if (found == .none and units and !same) .failed else found;
}

fn spelled(op: Operator) []const u8 {
    return switch (op) {
        .prefix_plus => "+",
        .prefix_minus => "-",
        .prefix_not => "!",
        .prefix_complement => "~",
        .prefix_increment, .postfix_increment => "++",
        .prefix_decrement, .postfix_decrement => "--",
        else => @tagName(op),
    };
}

/// The type of an argument where `want` is; null: it has none.
fn argument(r: *Resolver, node: *const Node, flow: *Flow, want: Type) Error!?Type {
    const t = try r.expression(node, flow, want, false) orelse return null;
    if (t == .void) return null;
    if (t.isNullable()) {
        const at = Resolver.unwrapped(node);
        if (at.data == .identifier) if (flow.lookup(at.data.identifier.text)) |l| if (l.index) |i| if (l.of == flow.target and flow.local(i).nonnull) return t.nonNull();
    }
    return t;
}

/// A version these can be given to.
const Candidate = struct {
    version: Version,
    f: *Function,
    /// For each: how far it is from what the version takes, that, and how
    /// that is written, null for what a method is of.
    costs: []const u32,
    types: []const Type,
    nodes: []const ?*const Node,
};

fn pick(r: *Resolver, node: *const Node, name: []const u8, all: []const Version, type_arguments: ?[]const *Node, written: []const *Node, flow: *Flow, says: bool) Error!Picked {
    const p = r.p();
    var fitting: std.ArrayList(Candidate) = .empty;
    {
        p.muted += 1;
        defer p.muted -= 1;
        for (all) |v| if (try candidate(r, node, v, type_arguments, written, flow)) |c| try fitting.append(r.a, c);
    }
    if (fitting.items.len == 0) {
        if (says) try none(r, node, name, all, written, flow);
        return if (says) .failed else .none;
    }
    var best: std.ArrayList(Candidate) = .empty;
    for (fitting.items, 0..) |x, i| {
        for (fitting.items, 0..) |y, j| {
            if (i != j and try closer(r, y, x)) break;
        } else try best.append(r.a, x);
    }
    if (best.items.len != 1) {
        if (says) {
            var texts: std.ArrayList(u8) = .empty;
            for (best.items, 0..) |x, i| {
                if (i > 0) try texts.appendSlice(r.a, " and ");
                try takes(r, x.version.e, &texts);
            }
            try p.report(flow.source.scope.file, .version_several, node.range, &.{ name, try given(r, written, flow), texts.items });
        }
        return .failed;
    }
    const found = best.items[0];
    if (try whenRun(r, found, all, written, flow)) |other| {
        if (says) {
            var text: std.ArrayList(u8) = .empty;
            try takes(r, other, &text);
            try p.report(flow.source.scope.file, .version_when_run, node.range, &.{ name, text.items });
        }
        return .failed;
    }
    return .{ .function = found.f };
}

/// That nothing takes these; or, if one of them is wrong itself, that.
fn none(r: *Resolver, node: *const Node, name: []const u8, all: []const Version, written: []const *Node, flow: *Flow) Error!void {
    for (written) |x| {
        r.p().muted += 1;
        const t = try argument(r, x, flow, .auto);
        r.p().muted -= 1;
        if (t != null) continue;
        const before = r.p().problems.items.len;
        _ = try r.expression(x, flow, .auto, true);
        if (r.p().problems.items.len > before) return;
    }
    var texts: std.ArrayList(u8) = .empty;
    for (all, 0..) |v, i| {
        if (i > 0) try texts.appendSlice(r.a, if (i == all.len - 1) " and " else ", ");
        try takes(r, v.e, &texts);
    }
    try r.p().report(flow.source.scope.file, .version_none, node.range, &.{ name, try given(r, written, flow), if (texts.items.len == 0) "none" else texts.items });
}

fn given(r: *Resolver, written: []const *Node, flow: *Flow) Error![]const u8 {
    r.p().muted += 1;
    defer r.p().muted -= 1;
    var out: std.ArrayList(u8) = .empty;
    for (written, 0..) |x, i| {
        if (i > 0) try out.appendSlice(r.a, ", ");
        try out.appendSlice(r.a, if (try argument(r, x, flow, .auto)) |t| t.text() else "?");
    }
    return out.items;
}

/// What a version takes, as it is written.
fn takes(r: *Resolver, e: *const Element, out: *std.ArrayList(u8)) Error!void {
    const source = e.file.tree.?.source;
    try out.append(r.a, '(');
    if (e.what.function.operator != null and e.flags.instance) {
        try out.appendSlice(r.a, "this");
        if (e.what.function.parameters().len > 0) try out.appendSlice(r.a, ", ");
    }
    for (e.what.function.parameters(), 0..) |x, i| {
        if (i > 0) try out.appendSlice(r.a, ", ");
        const q = x.data.parameter;
        if (q.kind == .rest) try out.appendSlice(r.a, "...");
        try out.appendSlice(r.a, source[q.type.range.start..q.type.range.end]);
    }
    try out.append(r.a, ')');
}

fn candidate(r: *Resolver, node: *const Node, v: Version, type_arguments: ?[]const *Node, written: []const *Node, flow: *Flow) Error!?Candidate {
    const e = v.e;
    if (type_arguments != null and !e.what.function.generic()) return null;
    // An operator of a class is a method of its left side.
    const first: usize = @intFromBool(e.what.function.operator != null and e.flags.instance and node.data != .call);
    const rest = written[first..];
    const parameters = e.what.function.parameters();
    const spreads = parameters.len > 0 and parameters[parameters.len - 1].data.parameter.kind == .rest;
    if (rest.len > parameters.len and !spreads) return null;
    const f = try r.inferFor(node, e, type_arguments, rest, flow, false) orelse return null;
    const s = f.signature;
    if (rest.len < s.required) return null;
    const costs = try r.a.alloc(u32, written.len);
    const types = try r.a.alloc(Type, written.len);
    const nodes = try r.a.alloc(?*const Node, written.len);
    for (written, costs, types, nodes, 0..) |x, *cost, *t, *n, i| {
        if (i < first) {
            t.* = s.this.?;
            n.* = null;
        } else if (spreads and i - first >= parameters.len - 1) {
            t.* = s.params[s.params.len - 1].class().?.arguments.?[0];
            n.* = parameters[parameters.len - 1].data.parameter.type.data.named_type.arguments[0];
        } else {
            t.* = s.params[i - first];
            n.* = parameters[i - first].data.parameter.type;
        }
        cost.* = try costOf(r, x, flow, t.*) orelse return null;
        if (n.*) |m| if (parameterOf(e, m) != null) {
            cost.* = anything;
        };
    }
    return .{ .version = v, .f = f, .costs = costs, .types = types, .nodes = nodes };
}

/// Of what takes anything, and of a 0 written where a unit is wanted.
const anything = 10000;
const zero = 20000;

/// How far `to` is from the argument; null: it cannot be passed.
fn costOf(r: *Resolver, x: *const Node, flow: *Flow, to: Type) Error!?u32 {
    const t = try argument(r, x, flow, to) orelse return null;
    if (!t.assignable(to, false)) return if (to.unit() != null and t.unit() == null and isZero(x)) zero else null;
    // What it is by itself: a number written is of the type that is wanted.
    const from = try argument(r, x, flow, .auto) orelse t;
    if (from == to) return 0;
    if (to.isReference()) {
        const own: u32 = @intFromBool(to.isNullable() and !t.isNullable());
        const c = t.class() orelse return own;
        const d = to.class() orelse return own;
        if (d.isInterface() and !c.isInterface()) return 1000 + own;
        var steps: u32 = 0;
        var at: ?*Class = c;
        while (at) |k| : (at = k.base) {
            if (k == d) break;
            steps += 2;
        }
        return steps + own;
    }
    if (from.isReference()) return 0;
    const size: u32 = to.size();
    if (to.isFloat()) return if (!from.isFloat()) 6000 + size else if (from.size() <= size) 5000 + size else 7000 + size;
    if (from.isFloat() or !from.assignable(to, false)) return 7000 + size;
    return 5000 + size + @as(u32, if (from.isSigned() == to.isSigned()) 0 else 100);
}

/// Whether it is a 0 written so.
pub fn isZero(whole: *const Node) bool {
    const node = Resolver.unwrapped(whole);
    return switch (node.data) {
        .integer => |v| v == 0,
        .float => |v| v == 0,
        .unary_prefix => |x| x.operator == .@"-" and isZero(x.operand),
        else => false,
    };
}

/// The type parameter of `e` that `node` is, alone.
fn parameterOf(e: *const Element, node: *const Node) ?[]const u8 {
    if (node.data != .named_type or node.data.named_type.arguments.len > 0) return null;
    return headOf(e, node);
}

/// That before any `<`.
fn headOf(e: *const Element, node: *const Node) ?[]const u8 {
    const n = node.data.named_type;
    if (n.name.len != 1) return null;
    const name = n.name[0].data.identifier.text;
    for (e.what.function.node.type_parameters orelse &.{}) |x|
        if (std.mem.eql(u8, x.data.type_parameter.name.data.identifier.text, name)) return name;
    return null;
}

/// Whether `x` suits better than `y`.
fn closer(r: *Resolver, x: Candidate, y: Candidate) Error!bool {
    var better = false;
    for (x.costs, y.costs, 0..) |a, b, i| {
        if (a > b) return false;
        if (a < b) {
            better = true;
            continue;
        }
        const up = covers(y, x, &.{i}, r);
        const down = covers(x, y, &.{i}, r);
        if (try down and !try up) return false;
        if (try up and !try down) better = true;
    }
    if (better) return true;
    const every = try r.a.alloc(usize, x.costs.len);
    for (every, 0..) |*i, n| i.* = n;
    const up = try covers(y, x, every, r);
    const down = try covers(x, y, every, r);
    if (up and down) return x.version.age < y.version.age;
    return up;
}

const Bound = std.StringHashMapUnmanaged(*const Node);

/// Whether all that `x` takes in these places `y` would take too, as they
/// are written.
fn covers(y: Candidate, x: Candidate, places: []const usize, r: *Resolver) Error!bool {
    var bound: Bound = .empty;
    for (places) |i| {
        const a = x.nodes[i];
        const b = y.nodes[i];
        if (a == null or b == null or !open(x.version.e, a.?)) {
            // Both took the same: so `y` takes this.
            if (x.types[i] != y.types[i]) return false;
            continue;
        }
        if (!open(y.version.e, b.?)) return false;
        if (!try matches(r, y.version.e, b.?, a.?, &bound)) return false;
    }
    return true;
}

/// Whether it is written with type parameters of `e`.
fn open(e: *const Element, node: *const Node) bool {
    return Resolver.mentions(node, e.what.function.node.type_parameters orelse return false);
}

fn matches(r: *Resolver, e: *const Element, pattern: *const Node, node: *const Node, bound: *Bound) Error!bool {
    if (pattern.data != .named_type) return alike(pattern, node);
    if (parameterOf(e, pattern)) |name| {
        const got = try bound.getOrPut(r.a, name);
        if (got.found_existing) return alike(got.value_ptr.*, node);
        got.value_ptr.* = node;
        return true;
    }
    if (node.data != .named_type) return false;
    const x = pattern.data.named_type;
    const y = node.data.named_type;
    if (x.arguments.len != y.arguments.len or x.nullable != y.nullable) return false;
    if (x.arguments.len == 0 or headOf(e, pattern) == null) {
        if (!sameName(x.name, y.name)) return false;
    }
    for (x.arguments, y.arguments) |p, q| if (!try matches(r, e, p, q, bound)) return false;
    return true;
}

fn sameName(x: []const *Node, y: []const *Node) bool {
    if (x.len != y.len) return false;
    for (x, y) |a, b| if (!std.mem.eql(u8, a.data.identifier.text, b.data.identifier.text)) return false;
    return true;
}

fn alike(x: *const Node, y: *const Node) bool {
    if (x == y) return true;
    if (x.data != .named_type or y.data != .named_type) return false;
    const a = x.data.named_type;
    const b = y.data.named_type;
    if (a.nullable != b.nullable or a.arguments.len != b.arguments.len or !sameName(a.name, b.name)) return false;
    for (a.arguments, b.arguments) |p, q| if (!alike(p, q)) return false;
    return true;
}

/// A closer version for what one of these may be when it runs, though it is
/// not declared so.
fn whenRun(r: *Resolver, found: Candidate, all: []const Version, written: []const *Node, flow: *Flow) Error!?*Element {
    r.p().muted += 1;
    defer r.p().muted -= 1;
    const now = try r.a.alloc(?*Class, written.len);
    var any = false;
    for (written, now) |x, *c| {
        c.* = if (try argument(r, x, flow, .auto)) |t| t.class() else null;
        const at = Resolver.unwrapped(x);
        const exact = at.data == .new or at.data == .assertion and at.data.assertion.kind != .non_null;
        if (exact or c.* == null or c.*.?.extenders.count() + c.*.?.implementers.count() == 0) c.* = null else any = true;
    }
    if (!any) return null;
    versions: for (all) |v| {
        if (v.e == found.version.e or v.e.what.function.generic() or v.e.what.function.operator != null and v.e.flags.instance) continue;
        const f = try r.function(v.e, null, .empty, false) orelse continue;
        const s = f.signature;
        if (written.len < s.required or written.len > s.params.len) continue;
        var below = false;
        for (written, s.params[0..written.len], now, found.types) |x, to, c, was| {
            if (!to.nonNull().assignable(was, false) and !found.version.e.what.function.generic()) continue :versions;
            if (try costOf(r, x, flow, to) != null) continue;
            const own = c orelse continue :versions;
            const other = to.class() orelse continue :versions;
            if (!own.anyBelowAssignable(other)) continue :versions;
            below = true;
        }
        if (below) return v.e;
    }
    return null;
}
