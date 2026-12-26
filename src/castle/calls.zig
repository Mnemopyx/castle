//! Calls into a program with the units its functions name, and what those of
//! the host that it imports must give (`crossing.zig` says how a module
//! tells them; Mnemopyx, 2026-12-25).
//!
//! A function found by name takes and gives quantities, whose units are
//! checked at each call (`Running.function`); one whose signature the host
//! knows as it is compiled is checked once, when it is found
//! (`Running.typed`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("wamr");
const castle = @import("castle");
const gom4z = @import("gom4z");
const units = gom4z.units;
const Unit = units.Unit;
const Quantity = units.Quantity;
const Running = @import("run.zig").Running;

/// gom4z's for a unit a program declares: it may not know it yet.
pub fn declared(name: []const u8, size: f64, dim: units.Dim) units.Error!Unit {
    const known = units.lookup(name) orelse return units.declare(.{ .name = name, .symbol = name, .dim = dim, .factor = size });
    const d = known.def();
    return if (d.factor == size and d.dim.eql(dim)) known else error.DimensionMismatch;
}

/// One of what a function takes, or what it gives.
pub const Value = struct {
    type: Type,
    unit: Unit = .one,
    /// An array of them.
    many: bool = false,
    /// It may be left out.
    optional: bool = false,

    pub const Type = enum { void, object, bool, i8, u8, i16, u16, i32, u32, i64, u64, isize, usize, f32, f64 };

    fn of(comptime T: type) units.Error!Value {
        if (T == void) return .{ .type = .void };
        if (@typeInfo(T) == .@"struct" and @hasDecl(T, "unit_symbol")) return .{ .type = typeOf(T.Plain), .unit = try T.unit() };
        return .{ .type = typeOf(T) };
    }
    fn typeOf(comptime T: type) Type {
        return if (@hasField(Type, @typeName(T))) @field(Type, @typeName(T)) else @compileError(@typeName(T) ++ " is no number of a script's");
    }
    fn slots(v: Value) usize {
        return switch (v.type) {
            .void => 0,
            .i64, .u64, .f64 => 2,
            else => 1,
        };
    }
    /// The same number, in the same unit.
    fn same(x: Value, y: Value) bool {
        return x.unit == y.unit and x.many == y.many and word(x.type) == word(y.type);
    }
    /// As a script calls it: its addresses have 32 bits.
    fn word(t: Type) Type {
        return switch (t) {
            .isize => .i32,
            .usize => .u32,
            else => t,
        };
    }

    pub fn format(v: Value, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (v.many) try w.writeAll("Array<");
        try w.writeAll(@tagName(v.type));
        if (v.unit != .one) try w.print("<{s}>", .{v.unit.symbol()});
        if (v.many) try w.writeByte('>');
    }
};

pub const Signature = struct {
    params: []const Value,
    result: Value,

    /// A Zig function's, with `gom4z.units.Number(f64, "mm")` where a
    /// number has a unit.
    pub fn of(comptime F: type) units.Error!Signature {
        const f = @typeInfo(F).@"fn";
        const Kept = struct {
            var params: [f.param_types.len]Value = undefined;
        };
        inline for (f.param_types, &Kept.params) |P, *v| v.* = try .of(P.?);
        return .{ .params = &Kept.params, .result = try .of(f.return_type.?) };
    }

    fn same(x: Signature, y: Signature) bool {
        if (x.params.len != y.params.len) return false;
        for (x.params, y.params) |a, b| if (!a.same(b)) return false;
        return x.result.same(y.result);
    }

    pub fn format(s: Signature, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeByte('(');
        for (s.params, 0..) |p, i| {
            if (i > 0) try w.writeAll(", ");
            try p.format(w);
        }
        try w.writeAll("): ");
        try s.result.format(w);
    }
};

/// A function of the host's, as it is registered with WAMR.
pub const Given = struct { module: []const u8, name: []const u8, signature: Signature };

/// What a module says of its functions.
pub const Types = struct {
    imports: []const Import = &.{},
    exports: std.StringHashMapUnmanaged(Signature) = .empty,
    /// Of a function with several, the exports that are they.
    versions: std.StringHashMapUnmanaged(std.ArrayList([]const u8)) = .empty,

    pub const Import = struct { module: []const u8, name: []const u8, signature: Signature };
    pub const ReadError = Allocator.Error || units.Error || error{BadModule};

    /// Those of a loaded module; none where it says nothing.
    pub fn of(a: Allocator, module: c.wasm_module_t) ReadError!Types {
        var n: u32 = 0;
        const p: [*]const u8 = @ptrCast(c.wasm_runtime_get_custom_section(module, castle.types_section, &n) orelse return .{});
        return read(a, p[0..n]);
    }

    pub fn read(a: Allocator, text: []const u8) ReadError!Types {
        var t: Types = .{};
        var imports: std.ArrayList(Import) = .empty;
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| {
            var words = std.mem.tokenizeScalar(u8, line, ' ');
            const what = std.meta.stringToEnum(enum { unit, import, @"export", version }, words.next().?) orelse return error.BadModule;
            const name = words.next() orelse return error.BadModule;
            switch (what) {
                .unit => {
                    const size = std.fmt.parseFloat(f64, words.next() orelse return error.BadModule) catch return error.BadModule;
                    if (!(size > 0) or std.math.isInf(size)) return error.BadModule;
                    var dim: units.Dim = .none;
                    while (words.next()) |x| {
                        const at = std.mem.indexOfScalar(u8, x, '^') orelse return error.BadModule;
                        const power = std.fmt.parseInt(i8, x[at + 1 ..], 10) catch return error.BadModule;
                        inline for (@typeInfo(units.Dim).@"struct".field_names) |d| {
                            if (std.mem.eql(u8, d, x[0..at])) @field(dim, d) = power;
                        }
                    }
                    _ = try declared(name, size, dim);
                },
                .import => {
                    const dot = std.mem.indexOfScalar(u8, name, '.') orelse return error.BadModule;
                    try imports.append(a, .{ .module = try written(a, name[0..dot]), .name = try written(a, name[dot + 1 ..]), .signature = try signature(a, &words) });
                },
                .@"export" => try t.exports.put(a, try written(a, name), try signature(a, &words)),
                .version => {
                    const all = try t.versions.getOrPutValue(a, try written(a, name), .empty);
                    try all.value_ptr.append(a, try written(a, words.next() orelse return error.BadModule));
                },
            }
        }
        t.imports = imports.items;
        return t;
    }

    fn signature(a: Allocator, words: *std.mem.TokenIterator(u8, .scalar)) ReadError!Signature {
        var params: std.ArrayList(Value) = .empty;
        while (words.next()) |x| {
            if (!std.mem.eql(u8, x, "->")) {
                try params.append(a, try value(x));
                continue;
            }
            return .{ .params = params.items, .result = try value(words.next() orelse break) };
        }
        return error.BadModule;
    }

    fn value(whole: []const u8) ReadError!Value {
        var v: Value = .{ .type = undefined };
        var x = whole;
        if (std.mem.endsWith(u8, x, "?")) {
            v.optional = true;
            x = x[0 .. x.len - 1];
        }
        const array = "Array<";
        if (std.mem.startsWith(u8, x, array) and x[x.len - 1] == '>') {
            v.many = true;
            x = x[array.len .. x.len - 1];
        }
        if (std.mem.indexOfScalar(u8, x, '<')) |at| {
            if (x[x.len - 1] != '>') return error.BadModule;
            v.unit = try units.parseUnit(x[at + 1 .. x.len - 1]);
            x = x[0..at];
        }
        v.type = std.meta.stringToEnum(Value.Type, x) orelse return error.BadModule;
        return v;
    }

    /// A name without what stands for its spaces.
    fn written(a: Allocator, name: []const u8) ReadError![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < name.len) : (i += 1) {
            if (name[i] != '\\') {
                try out.append(a, name[i]);
                continue;
            }
            if (i + 2 >= name.len) return error.BadModule;
            try out.append(a, std.fmt.parseInt(u8, name[i + 1 ..][0..2], 16) catch return error.BadModule);
            i += 2;
        }
        return out.items;
    }

    /// The first import that the host gives as something else, told; it is
    /// null where all fit. One the host says nothing of is as the program
    /// has it, as is one the program has as plain numbers: units are only
    /// for who names them.
    pub fn refused(t: *const Types, given: []const Given) ?struct { wanted: Import, given: Signature } {
        for (t.imports) |i| for (given) |g| {
            if (!std.mem.eql(u8, i.module, g.module) or !std.mem.eql(u8, i.name, g.name)) continue;
            if (!i.signature.same(g.signature)) return .{ .wanted = i, .given = g.signature };
        };
        return null;
    }
};

/// The most arguments a call from here has.
const most = 32;

pub const Error = units.Error || error{
    /// There is no function of that name, or it has several versions and
    /// none that takes just this.
    NoSuchFunction,
    /// It is there, and is not what the host takes it for.
    WrongSignature,
    WrongCount,
    WrongUnit,
    /// It takes or gives something else than numbers.
    NotANumber,
    /// Why is with the program (`Running.stopped`).
    Stopped,
};

pub const How = enum {
    /// A number in another unit than the function's is refused.
    exact,
    /// It is converted, where it is of the same kind.
    convert,
};

/// A program's function, found by name while the host runs.
pub const Function = struct {
    r: *Running,
    f: c.wasm_function_inst_t,
    signature: Signature,
    /// Told how many arguments there are, where some may be left out.
    count: c.wasm_function_inst_t = null,

    pub fn call(f: *const Function, args: []const Quantity, how: How) Error!Quantity {
        const s = f.signature;
        if (args.len > s.params.len or args.len < s.params.len and !s.params[args.len].optional) return error.WrongCount;
        var slots: [2 * most]u32 = @splat(0);
        var n: usize = 0;
        for (s.params, 0..) |p, i| {
            if (i < args.len) {
                const q = args[i];
                if (p.many or p.type == .object) return error.NotANumber;
                const v = if (q.unit == p.unit) q.v else if (how == .convert) try q.in(p.unit) else return error.WrongUnit;
                switch (p.type) {
                    .void, .object => unreachable,
                    .bool => slots[n] = @intFromBool(v != 0),
                    inline else => |t| put(slots[n..], (try units.Number(Zig(t), "").from(.of(v, .one))).v),
                }
            }
            n += p.slots();
        }
        if (s.result.many or s.result.type == .object) return error.NotANumber;
        try f.run(slots[0..@max(n, 2)], n, args.len);
        return .of(switch (s.result.type) {
            .void => 0,
            .object => unreachable,
            .bool => @floatFromInt(@intFromBool(slots[0] != 0)),
            inline else => |t| number: {
                const v = get(Zig(t), &slots);
                break :number if (@typeInfo(Zig(t)) == .float) v else @floatFromInt(v);
            },
        }, s.result.unit);
    }

    fn run(f: *const Function, slots: []u32, n: usize, args: usize) error{Stopped}!void {
        const r = f.r;
        r.world.cx.txns.begin();
        defer r.world.cx.txns.end();
        if (f.count) |count| {
            var told = [_]u32{@intCast(args)};
            if (!c.wasm_runtime_call_wasm(r.env, count, 1, &told)) return error.Stopped;
        }
        if (!c.wasm_runtime_call_wasm(r.env, f.f, @intCast(n), slots.ptr)) return error.Stopped;
    }
};

/// A program's function whose signature the host knows: `F` is
/// `fn (Mm, Mm) Mm2`, say, of `gom4z.units.Number`s and plain ones.
pub fn Typed(comptime F: type) type {
    const of = @typeInfo(F).@"fn";
    const Result = of.return_type.?;
    return struct {
        f: Function,

        /// `args`: a tuple.
        pub fn call(t: *const @This(), args: anytype) error{Stopped}!Result {
            comptime std.debug.assert(args.len == of.param_types.len and args.len <= most);
            var slots: [@max(2, 2 * of.param_types.len)]u32 = @splat(0);
            var n: usize = 0;
            inline for (of.param_types, 0..) |P, i| {
                const x: P.? = args[i];
                const v = if (@typeInfo(P.?) == .@"struct") x.v else x;
                put(slots[n..], v);
                n += if (@sizeOf(P.?) == 8) 2 else 1;
            }
            try t.f.run(&slots, n, args.len);
            if (Result == void) return;
            return if (@typeInfo(Result) == .@"struct") .of(get(Result.Plain, &slots)) else get(Result, &slots);
        }
    };
}

fn Zig(comptime t: Value.Type) type {
    return switch (t) {
        .void, .object => noreturn,
        .bool => bool,
        .i8 => i8,
        .u8 => u8,
        .i16 => i16,
        .u16 => u16,
        .i32, .isize => i32,
        .u32, .usize => u32,
        .i64 => i64,
        .u64 => u64,
        .f32 => f32,
        .f64 => f64,
    };
}

fn put(slots: []u32, v: anytype) void {
    const T = @TypeOf(v);
    switch (@typeInfo(T)) {
        .bool => slots[0] = @intFromBool(v),
        .float => if (T == f64) {
            slots[0..2].* = @bitCast(v);
        } else {
            slots[0] = @bitCast(v);
        },
        // Wasm's smaller numbers are i32, as their sign has it.
        .int => |i| if (i.bits == 64) {
            slots[0..2].* = @bitCast(v);
        } else {
            slots[0] = if (i.signedness == .signed) @bitCast(@as(i32, v)) else v;
        },
        else => comptime unreachable,
    }
}

fn get(comptime T: type, slots: []const u32) T {
    return switch (@typeInfo(T)) {
        .bool => slots[0] != 0,
        .float => if (T == f64) @bitCast(slots[0..2].*) else @bitCast(slots[0]),
        .int => |i| if (i.bits == 64) @bitCast(slots[0..2].*) else @truncate(if (i.signedness == .signed) @as(i32, @bitCast(slots[0])) else slots[0]),
        else => comptime unreachable,
    };
}

/// What Wasm says of a function that the module says nothing of.
fn unsaid(a: Allocator, inst: c.wasm_module_inst_t, f: c.wasm_function_inst_t) (Allocator.Error || error{WrongSignature})!Signature {
    const n = c.wasm_func_get_param_count(f, inst);
    var kinds: [most]c.wasm_valkind_t = undefined;
    if (n > most or c.wasm_func_get_result_count(f, inst) > 1) return error.WrongSignature;
    c.wasm_func_get_param_types(f, inst, &kinds);
    const params = try a.alloc(Value, n);
    for (params, kinds[0..n]) |*p, k| p.* = try ofKind(k);
    if (c.wasm_func_get_result_count(f, inst) == 0) return .{ .params = params, .result = .{ .type = .void } };
    c.wasm_func_get_result_types(f, inst, &kinds);
    return .{ .params = params, .result = try ofKind(kinds[0]) };
}
fn ofKind(k: c.wasm_valkind_t) error{WrongSignature}!Value {
    return .{ .type = switch (k) {
        c.WASM_I32 => .i32,
        c.WASM_I64 => .i64,
        c.WASM_F32 => .f32,
        c.WASM_F64 => .f64,
        else => return error.WrongSignature,
    } };
}

fn named(r: *Running, name: []const u8) Error!Function {
    const a = r.arena.allocator();
    const z = try a.dupeSentinel(u8, name, 0);
    const f = c.wasm_runtime_lookup_function(r.inst, z) orelse return error.NoSuchFunction;
    const s = r.types.exports.get(name) orelse try unsaid(a, r.inst, f);
    if (s.params.len > most) return error.WrongSignature;
    return .{ .r = r, .f = f, .signature = s, .count = c.wasm_runtime_lookup_function(r.inst, "__setArgumentsLength") };
}

/// See `Running.function`.
pub fn function(r: *Running, name: []const u8, args: []const Unit) Error!Function {
    const all = r.types.versions.get(name) orelse return named(r, name);
    next: for (all.items) |v| {
        const f = try named(r, v);
        const s = f.signature;
        if (args.len > s.params.len or args.len < s.params.len and !s.params[args.len].optional) continue;
        for (args, s.params[0..args.len]) |u, p| if (p.unit != u) continue :next;
        return f;
    }
    return error.NoSuchFunction;
}

/// See `Running.typed`.
pub fn typed(r: *Running, comptime F: type, name: []const u8) Error!Typed(F) {
    const wanted: Signature = try .of(F);
    if (r.types.versions.get(name)) |all| {
        for (all.items) |v| {
            const f = try named(r, v);
            if (f.signature.same(wanted)) return .{ .f = f };
        }
        return error.NoSuchFunction;
    }
    const f = try named(r, name);
    // Wasm does not say which of its i32 are smaller, or have no sign.
    if (r.types.exports.contains(name)) {
        if (!f.signature.same(wanted)) return error.WrongSignature;
    } else {
        if (f.signature.params.len != wanted.params.len) return error.WrongSignature;
        for (f.signature.params, wanted.params) |x, y| if (!fits(x, y)) return error.WrongSignature;
        if (!fits(f.signature.result, wanted.result)) return error.WrongSignature;
    }
    return .{ .f = f };
}
fn fits(wasm: Value, v: Value) bool {
    if (v.unit != .one) return false;
    return wasm.type == switch (v.type) {
        .void, .f32, .f64, .i64 => v.type,
        .u64 => .i64,
        else => .i32,
    };
}
