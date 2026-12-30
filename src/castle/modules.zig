//! Compiled modules other files import without their source (Mnemopyx,
//! 2026-12-29; design: https://claude.ai/artifact/SB74SXMKEJoh5jbqkF9w6R,
//! "Separate compilation"). None of it is asc's: a module compiled with
//! `Options.library` runs like any other, and has a section of its own that
//! says what is in it.
//!
//! That section holds each of its files as text, the bodies taken out of all
//! functions that are compiled once and for all, and those bodies as IR. What
//! stays as text is what whoever imports it must compile for itself: generic
//! functions and classes, what is `@inline`, first values, statements outside
//! functions. Nobody writes a header.
//!
//! An importing program reads the text as any file's. A function without a
//! body there gets the one that is kept, once something needs it. So all ends
//! in one module: calls are of functions of the module itself, chosen while
//! compiling, there is one heap, and methods overridden in one file are found
//! from another.
//!
//! In a body, what another module would number otherwise is named: functions,
//! variables, texts and other data, classes. These numbers are found by
//! compiling twice, each kind counting from elsewhere the second time: what
//! differs by just that much is such a number. A body where something else
//! differs stays as text.

const std = @import("std");
const Allocator = std.mem.Allocator;
const as = @import("assemblyscript");
const ir = @import("ir.zig");
const program = @import("program.zig");
const convert = @import("convert.zig");
const objects = @import("objects.zig");
const gom = @import("gom.zig");
const units = @import("units.zig");
const dispatch = @import("dispatch.zig");
const wasm = @import("wasm.zig");
const Type = @import("types.zig").Type;
const Class = @import("class.zig").Class;
const Signature = @import("class.zig").Signature;
const Program = program.Program;
const Element = program.Element;
const File = program.File;
const Function = program.Function;
const Converter = convert.Converter;
const Node = as.Node;
const Expr = ir.Expr;
const Error = Allocator.Error;

pub const section = "castle.module";
/// Of the section's form: another is not read.
const form = 1;

/// How far each kind of number is moved the second time.
pub const Shift = struct {
    class: u32 = 0,
    signature: u32 = 0,
    memory: u32 = 0,
    table: u32 = 0,
    gom_class: u32 = 0,
    gom_field: u32 = 0,

    pub const second: Shift = .{ .class = 0x30001, .signature = 0x500003, .memory = 0x10000000, .table = 0x700005, .gom_class = 0xb00007, .gom_field = 0xd0000b };
};

/// Of a program that is compiled for others to import.
pub const Making = struct {
    shift: Shift = .{},
    /// It is not to be a module: only what was made is wanted.
    keeps: bool = false,
    /// That, before the stack is put in.
    made: ?*Converter = null,
    /// Calls that go to that very function, whatever may stand for it.
    direct: std.AutoHashMapUnmanaged(*const Expr, void) = .empty,
};

const Bytes = std.ArrayList(u8);

// What both sides name things by

/// Files as a module names them: from the folder of its first.
const Files = struct {
    p: *Program,
    folder: []const u8,
    own: []const Own,

    const Own = struct { name: []const u8, file: ?*File };

    fn nameOf(s: *const Files, f: *const File) Error![]const u8 {
        if (std.mem.startsWith(u8, f.path, "~lib/")) return f.path;
        for (s.own) |o| if (o.file == f) return o.name;
        return relative(s.p.a, s.folder, f.path);
    }

    fn find(s: *const Files, name: []const u8) Error!?*File {
        for (s.own) |o| if (o.file != null and std.mem.eql(u8, o.name, name)) return o.file;
        if (!std.mem.startsWith(u8, name, "~lib/")) return s.p.files.get(try joined(s.p.a, s.folder, name));
        for (program.library_files) |l| if (std.mem.eql(u8, l.path, name)) return try s.p.libraryFile(name);
        return s.p.files.get(name);
    }
};

fn joined(a: Allocator, folder: []const u8, name: []const u8) Error![]const u8 {
    return program.normalized(a, try std.mem.concat(a, u8, &.{ folder, "/", name }));
}

fn relative(a: Allocator, folder: []const u8, path: []const u8) Error![]const u8 {
    if (std.mem.eql(u8, folder, ".")) return path;
    var up = std.mem.splitScalar(u8, folder, '/');
    var rest = path;
    while (up.next()) |part| {
        if (rest.len > part.len and std.mem.startsWith(u8, rest, part) and rest[part.len] == '/') {
            rest = rest[part.len + 1 ..];
            continue;
        }
        var out: Bytes = .empty;
        try out.appendSlice(a, "../");
        while (up.next() != null) try out.appendSlice(a, "../");
        try out.appendSlice(a, rest);
        return out.items;
    }
    return rest;
}

/// Writes names of functions, classes and types: the same bytes for the same
/// thing, on both sides.
const Names = struct {
    a: Allocator,
    files: *const Files,
    out: *Bytes,
    /// Classes named, by how they are.
    classes: ?*std.StringArrayHashMapUnmanaged(*const Class) = null,

    fn byte(w: Names, b: u8) Error!void {
        try w.out.append(w.a, b);
    }
    fn uint(w: Names, n: usize) Error!void {
        try wasm.uint(w.out, w.a, n);
    }
    fn text(w: Names, s: []const u8) Error!void {
        try w.uint(s.len);
        try w.out.appendSlice(w.a, s);
    }

    /// One that is not in what makes a class or function for its types.
    fn element(w: Names, e: *const Element) Error!void {
        var path: std.ArrayList([]const u8) = .empty;
        var at = e;
        while (at.parent) |up| : (at = up) try path.append(w.a, at.name);
        // What every file has may be another in another program (`uses`).
        const everywhere = path.items.len == 1 and at.file.library and try w.files.p.global(e.name) == e;
        try w.text(if (everywhere) "" else try w.files.nameOf(at.file));
        try w.uint(path.items.len);
        var i = path.items.len;
        while (i > 0) : (i -= 1) try w.text(path.items[i - 1]);
    }

    fn class(w: Names, k: *const Class) Error!void {
        const from = w.out.items.len;
        try w.element(k.prototype);
        try w.types(k.arguments);
        // The members of a number or a function are in a class.
        try w.byte(@intFromBool(k.wraps != null));
        if (k.wraps) |t| try w.type(t);
        if (w.classes) |all| try all.put(w.a, try w.a.dupe(u8, w.out.items[from..]), k);
    }

    fn types(w: Names, all: ?[]const Type) Error!void {
        const ts = all orelse &.{};
        try w.uint(ts.len);
        for (ts) |t| try w.type(t);
    }

    fn @"type"(w: Names, t: Type) Error!void {
        if (t.class()) |k| {
            try w.byte(if (t.isNullable()) 'C' else 'c');
            return w.class(k);
        }
        if (t.signature()) |s| {
            try w.byte(if (t.isNullable()) 'S' else 's');
            return w.signature(s);
        }
        if (t.unit()) |u| {
            try w.byte('n');
            try w.type(t.plain());
            return w.type(u);
        }
        if (t.asUnit()) |u| {
            try w.byte('u');
            try w.uint(u.factors.len);
            for (u.factors) |f| {
                try w.element(f.of.element.?);
                try w.byte(@bitCast(f.power));
            }
            return;
        }
        try w.byte('.');
        try w.uint(@backingInt(t));
    }

    fn signature(w: Names, s: *const Signature) Error!void {
        try w.types(s.params);
        try w.type(s.result);
        try w.byte(@intFromBool(s.this != null));
        if (s.this) |t| try w.type(t);
        try w.uint(s.required);
        try w.byte(@intFromBool(s.rest));
    }

    /// Null: one that has no name of its own, as those in others.
    fn function(w: Names, f: *const Function) Error!bool {
        const e = f.element;
        const up = e.parent orelse return false;
        switch (up.what) {
            .instance => |k| {
                try w.byte(1);
                try w.class(k);
            },
            .file, .namespace, .class => {
                try w.byte(0);
                try w.element(up);
            },
            else => return false,
        }
        // A property's are called otherwise.
        const accessor = e.flags.get or e.flags.set;
        try w.text(if (accessor) program.nameOf(f.node.name) else e.name);
        try w.byte(if (e.flags.get) 1 else if (e.flags.set) 2 else 0);
        try w.types(f.arguments);
        try w.types(f.signature.params);
        try w.type(f.signature.result);
        return true;
    }
};

/// What another compiler of the same classes must have come to.
fn layout(a: Allocator, k: *const Class, of: *const Program) Error!u64 {
    var out: Bytes = .empty;
    try sketch(a, &out, k, of);
    return std.hash.Wyhash.hash(form, out.items);
}

fn sketch(a: Allocator, out: *Bytes, k: *const Class, of: *const Program) Error!void {
    if (k.base) |b| try sketch(a, out, b, of);
    try out.print(a, "{s}:{d}:{}:{}", .{ k.prototype.name, k.size, k.isInterface(), gom.isHosted(of, k) });
    var own: objects.Own = .{ .k = k };
    while (own.next()) |x| {
        try out.print(a, ",{s}@{d}=", .{ x.element.name, x.offset orelse 0 });
        try sketchType(a, out, x.type);
    }
    try out.append(a, ';');
}

/// Without files: these may be elsewhere.
fn sketchType(a: Allocator, out: *Bytes, t: Type) Error!void {
    if (t.class()) |k| {
        try out.appendSlice(a, k.prototype.name);
        for (k.arguments orelse &.{}) |x| {
            try out.append(a, '<');
            try sketchType(a, out, x);
        }
        if (t.isNullable()) try out.append(a, '?');
    } else if (t.signature()) |s| {
        for (s.params) |x| {
            try out.append(a, '(');
            try sketchType(a, out, x);
        }
        try out.append(a, '>');
        try sketchType(a, out, s.result);
    } else try out.appendSlice(a, t.text());
}

// Making a module others can import

/// The section of a program, compiled twice.
pub fn write(a: Allocator, one: *const Making, two: *const Making) Error![]const u8 {
    const c = one.made.?;
    const p = c.p;
    const first = p.files.values()[0];
    var own: std.ArrayList(Files.Own) = .empty;
    const folder = program.folderOf(first.path);
    for (p.files.values()) |f| {
        if (f.library or f.of != null) continue;
        try own.append(a, .{ .name = if (std.mem.startsWith(u8, f.path, "~lib/")) f.path else try relative(a, folder, f.path), .file = f });
    }
    const files: Files = .{ .p = p, .folder = folder, .own = own.items };
    var w: Writer = .{ .a = a, .files = &files, .c = c, .d = two.made.?, .one = one, .shift = two.shift };
    try w.prepare();

    // The functions that are whole once here, and with them those they hold.
    var taken: std.AutoHashMapUnmanaged(*const Node.Function, void) = .empty;
    var bodies: Bytes = .empty;
    var n: usize = 0;
    for (c.sources.items, 0..) |source, i| {
        const f = source orelse continue;
        const e = f.element;
        if (e.file.library or e.file.of != null or f.state != .compiled) continue;
        // One that is not written has the declaration of its base's.
        if (f.implicit) continue;
        if (f.node.body == null or e.decorators.contains(.@"inline") or f.arguments != null) continue;
        if (w.roles.contains(@intCast(i))) continue;
        if (e.class()) |k| if (k.arguments != null) continue;
        if (!try w.named(f)) continue;
        const inner = w.inner.items.len;
        w.fits = true;
        w.out = .empty;
        _ = try w.names().function(f);
        const key = w.out.items;
        w.out = .empty;
        try w.body(f, @intCast(i));
        while (w.fits and w.written < w.inner.items.len) {
            const g = w.inner.items[w.written];
            const outer = w.out;
            w.out = .empty;
            try w.names().signature(g.f.signature);
            try w.body(g.f, g.f.index.?);
            g.bytes = w.out.items;
            w.out = outer;
            w.written += 1;
        }
        if (!w.fits) {
            // It stays as text, and so do those in it.
            for (w.inner.items[inner..]) |g| _ = w.inner_of.remove(g.f);
            w.inner.shrinkRetainingCapacity(inner);
            w.written = inner;
            continue;
        }
        try taken.put(a, f.node, {});
        try put(&bodies, a, key);
        try put(&bodies, a, w.out.items);
        n += 1;
    }

    var out: Bytes = .empty;
    try wasm.uint(&out, a, form);
    try wasm.uint(&out, a, @intCast(@backingInt(p.runtime)));
    try wasm.uint(&out, a, own.items.len);
    for (own.items) |o| {
        try put(&out, a, o.name);
        try put(&out, a, o.file.?.simpleName());
        try put(&out, a, try stripped(a, o.file.?, &taken));
    }
    try wasm.uint(&out, a, w.symbols.count());
    for (w.symbols.keys()) |s| try put(&out, a, s);
    try wasm.uint(&out, a, w.data.count());
    for (w.data.values()) |d| try out.appendSlice(a, d.bytes);
    try wasm.uint(&out, a, w.inner.items.len);
    for (w.inner.items) |g| try put(&out, a, g.bytes);
    try wasm.uint(&out, a, n);
    try out.appendSlice(a, bodies.items);
    try wasm.uint(&out, a, w.classes.count());
    for (w.classes.keys(), w.classes.values()) |key, k| {
        try put(&out, a, key);
        var hash: [8]u8 = undefined;
        std.mem.writeInt(u64, &hash, try layout(a, k, p), .little);
        try out.appendSlice(a, &hash);
    }
    return out.items;
}

fn put(out: *Bytes, a: Allocator, bytes: []const u8) Error!void {
    try wasm.uint(out, a, bytes.len);
    try out.appendSlice(a, bytes);
}

/// The text of `f` without the bodies that are kept: what is left is at the
/// line and column it was.
fn stripped(a: Allocator, f: *const File, taken: *const std.AutoHashMapUnmanaged(*const Node.Function, void)) Error![]const u8 {
    const tree = &f.tree.?;
    var out: Bytes = .empty;
    var from: usize = 0;
    for (tree.root.data.file.statements) |s| try strip(a, tree.source, s, taken, &out, &from);
    try out.appendSlice(a, tree.source[from..]);
    return out.items;
}

fn strip(a: Allocator, source: []const u8, node: *const Node, taken: *const std.AutoHashMapUnmanaged(*const Node.Function, void), out: *Bytes, from: *usize) Error!void {
    switch (node.data) {
        .function, .method => |*f| {
            if (!taken.contains(f)) return;
            const at = f.body.?.range;
            try out.appendSlice(a, source[from.*..at.start]);
            try out.append(a, ';');
            const body = source[at.start..at.end];
            const lines = std.mem.countScalar(u8, body, '\n');
            try out.appendNTimes(a, '\n', lines);
            // As many bytes as are on its last line.
            const last = if (std.mem.lastIndexOfScalar(u8, body, '\n')) |i| body.len - i - 1 else body.len - 1;
            try out.appendNTimes(a, ' ', last);
            from.* = at.end;
        },
        .class => |k| for (k.members) |m| try strip(a, source, m, taken, out, from),
        .namespace => |n| for (n.members) |m| try strip(a, source, m, taken, out, from),
        .export_default => |d| try strip(a, source, d.declaration, taken, out, from),
        else => {},
    }
}

/// Added to a load's type where it is of type information.
const types_load: u8 = 0x10;

const Writer = struct {
    a: Allocator,
    files: *const Files,
    c: *Converter,
    /// The same, its numbers counted from elsewhere.
    d: *Converter,
    one: *const Making,
    shift: Shift,
    out: Bytes = .empty,
    /// Nothing was found so far that cannot be named.
    fits: bool = true,
    symbols: std.StringArrayHashMapUnmanaged(void) = .empty,
    classes: std.StringArrayHashMapUnmanaged(*const Class) = .empty,
    data: std.AutoArrayHashMapUnmanaged(u32, Segment) = .empty,
    inner: std.ArrayList(*Inner) = .empty,
    inner_of: std.AutoHashMapUnmanaged(*const Function, u32) = .empty,
    written: usize = 0,

    /// Functions made for others, and those that check or name something.
    roles: std.AutoHashMapUnmanaged(u32, Role) = .empty,
    variables: std.AutoHashMapUnmanaged(u32, *const Element) = .empty,
    texts: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    values: std.AutoHashMapUnmanaged(u32, *const Function) = .empty,

    const Inner = struct { f: *const Function, bytes: []const u8 = "" };
    const Segment = struct { bytes: []const u8 = "", fits: bool = true };
    const Role = union(enum) { chooses: *const Function, fills: *const Function, checks: *const Element, names: *const Element };

    fn names(w: *Writer) Names {
        return .{ .a = w.a, .files = w.files, .out = &w.out, .classes = &w.classes };
    }
    fn byte(w: *Writer, b: u8) Error!void {
        try w.out.append(w.a, b);
    }
    fn uint(w: *Writer, n: usize) Error!void {
        try wasm.uint(&w.out, w.a, n);
    }

    fn prepare(w: *Writer) Error!void {
        const a = w.a;
        const c = w.c;
        for (c.sources.items) |source| if (source) |f| {
            if (f.filling) |g| try w.roles.put(a, g.index.?, .{ .fills = f });
            if (f.chooser) |g| try w.roles.put(a, g.index.?, .{ .chooses = f });
        };
        for (c.made.checks.keys(), c.made.checks.values()) |e, i| try w.roles.put(a, i, .{ .checks = e });
        var named_ = c.made.names.iterator();
        while (named_.next()) |x| try w.roles.put(a, x.value_ptr.*, .{ .names = x.key_ptr.* });
        for (c.p.files.values()) |f| try w.variablesOf(&f.element);
        var texts = c.made.strings.iterator();
        while (texts.next()) |x| try w.texts.put(a, x.value_ptr.*, x.key_ptr.*);
        for (c.made.table.items) |x| if (x.f.object) |at| try w.values.put(a, at, x.f);
    }

    fn variablesOf(w: *Writer, in: *const Element) Error!void {
        for (in.members.values()) |e| {
            if (e.parent != in) continue;
            switch (e.what) {
                .global => |g| if (g.state == .done and g.value == null and !g.unit) try w.variables.put(w.a, g.index, e),
                .value => |v| if (v.compiled and v.value == null) try w.variables.put(w.a, v.index, e),
                else => {},
            }
            try w.variablesOf(e);
        }
    }

    /// Whether it can be found again by its name.
    fn named(w: *Writer, f: *const Function) Error!bool {
        const outer = w.out;
        defer w.out = outer;
        w.out = .empty;
        if (!try w.names().function(f)) return false;
        var r: Reader = .{ .bytes = w.out.items, .p = w.c.p, .files = w.files };
        const g = r.function() catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return false,
        };
        return g == f;
    }

    fn body(w: *Writer, f: *const Function, i: u32) Error!void {
        const x = w.c.functions.items[i];
        const y = w.d.functions.items[i];
        const flags = f.flow.?.flags;
        try w.byte(@as(u8, @intFromBool(flags.returns_wrapped)) | @as(u8, @intFromBool(flags.returns_nonnull)) << 1);
        try w.uint(x.locals.len);
        for (x.locals) |l| try w.byte(@backingInt(l));
        try w.list(x.code, y.code);
    }

    fn list(w: *Writer, xs: []const *const Expr, ys: []const *const Expr) Error!void {
        if (xs.len != ys.len) {
            w.fits = false;
            return;
        }
        try w.uint(xs.len);
        for (xs, ys) |x, y| try w.expr(x, y);
    }

    /// Bytes that say what something is, once in the module.
    fn symbol(w: *Writer, kind: Kind, what: anytype) Error!usize {
        const outer = w.out;
        w.out = .empty;
        try w.byte(@backingInt(kind));
        const T = @TypeOf(what);
        if (T == *const Function) {
            if (!try w.names().function(what)) w.fits = false;
        } else if (T == *const Element) {
            try w.names().element(what);
        } else if (T == *const Class) {
            try w.names().class(what);
        } else if (T == *const Signature) {
            try w.names().signature(what);
        } else if (T == []const u8) {
            try w.names().text(what);
        } else if (T == usize) {
            try w.uint(what);
        } else comptime unreachable;
        const got = try w.symbols.getOrPut(w.a, w.out.items);
        w.out = outer;
        return got.index;
    }

    /// `f` itself, named or by its place among those that are not.
    fn functionSymbol(w: *Writer, named_kind: Kind, inner_kind: Kind, f: *const Function) Error!usize {
        if (try w.named(f)) return w.symbol(named_kind, f);
        const got = try w.inner_of.getOrPut(w.a, f);
        if (!got.found_existing) {
            const own = f.node.body != null and !f.imported and f.state == .compiled and !w.roles.contains(f.index.?);
            if (!own) {
                w.fits = false;
                _ = w.inner_of.remove(f);
                return 0;
            }
            got.value_ptr.* = @intCast(w.inner.items.len);
            const g = try w.a.create(Inner);
            g.* = .{ .f = f };
            try w.inner.append(w.a, g);
        }
        return w.symbol(inner_kind, @as(usize, got.value_ptr.*));
    }

    fn variable(w: *Writer, x: u32, y: u32) Error!void {
        if (x != y) w.fits = false;
        if (w.c.arguments == x) return w.uint(try w.symbol(.arguments, @as(usize, 0)));
        const e = w.variables.get(x) orelse {
            w.fits = false;
            return;
        };
        try w.uint(try w.symbol(.variable, e));
    }

    fn call(w: *Writer, at: *const Expr) Error!void {
        const f = at.call.f;
        switch (f) {
            .import => unreachable,
            .host => |i| {
                if (w.c.imported.get(i)) |g| {
                    try w.byte(0);
                    return w.uint(try w.symbol(.function, @as(*const Function, g)));
                }
                var all = w.c.gom.imports.iterator();
                while (all.next()) |x| if (x.value_ptr.* == i) {
                    const h = w.c.imports.items[i];
                    var s: Bytes = .empty;
                    try s.append(w.a, if (h.result) |r| @backingInt(r) else 0xff);
                    for (h.params) |v| try s.append(w.a, @backingInt(v));
                    try s.append(w.a, 0xff);
                    try s.appendSlice(w.a, x.key_ptr.*);
                    try w.byte(0);
                    return w.uint(try w.symbol(.host, @as([]const u8, s.items)));
                };
                w.fits = false;
            },
            .func => |i| {
                if (w.roles.get(i)) |role| {
                    switch (role) {
                        .chooses => |g| {
                            try w.byte(1);
                            return w.uint(try w.symbol(.function, g));
                        },
                        .fills => |g| {
                            try w.byte(0);
                            return w.uint(try w.symbol(.filling, g));
                        },
                        .checks => |e| {
                            try w.byte(0);
                            return w.uint(if (e.what == .instance)
                                try w.symbol(.check, @as(*const Class, e.what.instance))
                            else
                                try w.symbol(.check_any, e));
                        },
                        .names => |e| {
                            try w.byte(0);
                            return w.uint(try w.symbol(.names, e));
                        },
                    }
                }
                const g = w.c.sources.items[i] orelse {
                    w.fits = false;
                    return;
                };
                // One that nothing stands for here may be overridden there.
                const very = w.one.direct.contains(at) or overridden(g);
                try w.byte(@intFromBool(!very));
                try w.uint(try w.functionSymbol(.function, .inner, g));
            },
        }
    }

    /// A number that may be one of those the module has its own of.
    fn number(w: *Writer, x: u32, y: u32) Error!void {
        const moved = y -% x;
        const s = w.shift;
        if (moved == 0) {
            try w.byte(0);
            return wasm.int(&w.out, w.a, @as(i32, @bitCast(x)));
        }
        try w.byte(1);
        const r = &w.c.p.resolver;
        if (moved == s.memory) {
            const at = for (w.c.data.items, 0..) |d, i| {
                if (x >= d.at and x < d.at + d.bytes.len) break i;
            } else for (w.c.data.items, 0..) |d, i| {
                if (x == d.at + d.bytes.len) break i;
            } else return w.cannot();
            const from = w.c.data.items[at].at;
            // An object's address is that of its first field.
            const object = from + objects.overhead;
            const over = x -% object;
            if (w.texts.get(object)) |t| {
                try w.uint(try w.symbol(.text, t));
                return wasm.int(&w.out, w.a, @as(i32, @bitCast(over)));
            }
            if (w.values.get(object)) |f| {
                try w.uint(try w.functionSymbol(.value, .inner_value, f));
                return wasm.int(&w.out, w.a, @as(i32, @bitCast(over)));
            }
            const got = try w.data.getOrPut(w.a, @intCast(at));
            const index = got.index;
            if (!got.found_existing) {
                got.value_ptr.* = .{};
                const outer = w.out;
                w.out = .empty;
                try w.segment(@intCast(at));
                w.data.values()[index] = .{ .bytes = w.out.items, .fits = w.fits };
                w.out = outer;
            }
            if (!w.data.values()[index].fits) return w.cannot();
            try w.uint(try w.symbol(.data, index));
            return wasm.int(&w.out, w.a, @as(i32, @bitCast(x - from)));
        }
        try w.uint(if (moved == s.class)
            if (x < r.managed.items.len) try w.symbol(.class, @as(*const Class, r.managed.items[x])) else return w.cannot()
        else if (moved == s.signature)
            if (x < r.signatures.count()) try w.symbol(.signature, @as(*const Signature, r.signatures.values()[x])) else return w.cannot()
        else if (moved == s.gom_class)
            if (x < w.c.gom.classes.count()) try w.symbol(.gom_class, @as(*const Class, w.c.gom.classes.keys()[x])) else return w.cannot()
        else if (moved == s.gom_field) field: {
            if (x >= w.c.gom.fields.count()) return w.cannot();
            const g = w.c.gom.fields.keys()[x].setter orelse return w.cannot();
            break :field try w.symbol(.gom_field, @as(*const Function, g));
        } else return w.cannot());
        try wasm.int(&w.out, w.a, 0);
    }

    fn cannot(w: *Writer) void {
        w.fits = false;
    }

    fn segment(w: *Writer, i: u32) Error!void {
        const x = w.c.data.items[i];
        const y = w.d.data.items[i];
        try w.byte(@intCast(x.at % 16));
        try put(&w.out, w.a, x.bytes);
        const outer = w.out;
        w.out = .empty;
        var n: usize = 0;
        var at: usize = 0;
        while (at + 4 <= x.bytes.len) : (at += 4) {
            const v = std.mem.readInt(u32, x.bytes[at..][0..4], .little);
            const u = std.mem.readInt(u32, y.bytes[at..][0..4], .little);
            if (v == u) continue;
            n += 1;
            try w.uint(at);
            try w.number(v, u);
        }
        const moved = w.out;
        w.out = outer;
        try w.uint(n);
        try w.out.appendSlice(w.a, moved.items);
    }

    fn expr(w: *Writer, x: *const Expr, y: *const Expr) Error!void {
        if (!w.fits) return;
        const Tag = std.meta.Tag(Expr);
        if (@as(Tag, x.*) != @as(Tag, y.*)) return w.cannot();
        try w.byte(@backingInt(@as(Tag, x.*)));
        switch (x.*) {
            .i32 => |v| try w.number(@bitCast(v), @bitCast(y.i32)),
            .i64 => |v| try w.bits(u64, @bitCast(v), @bitCast(y.i64)),
            .f32 => |v| try w.bits(u32, @bitCast(v), @bitCast(y.f32)),
            .f64 => |v| try w.bits(u64, @bitCast(v), @bitCast(y.f64)),
            .get => |l| try w.uint(l),
            .set => |s| {
                try w.uint(s.local);
                try w.expr(s.x, y.set.x);
            },
            .tee => |s| {
                try w.uint(s.local);
                try w.expr(s.x, y.tee.x);
            },
            .un => |u| {
                try w.uint(@backingInt(u.op));
                try w.expr(u.x, y.un.x);
            },
            .bin => |b| {
                try w.uint(@backingInt(b.op));
                try w.expr(b.x, y.bin.x);
                try w.expr(b.y, y.bin.y);
            },
            .load => |l| {
                if (l.offset != y.load.offset) return w.cannot();
                try w.byte(@as(u8, @backingInt(l.type)) + if (l.types) types_load else 0);
                try w.maybe(l.at, y.load.at);
                try w.uint(l.offset);
                try w.byte(l.bytes orelse 0);
                try w.byte(@intFromBool(l.signed));
            },
            .load_byte => |l| {
                if (l.offset != y.load_byte.offset) return w.cannot();
                try w.expr(l.at, y.load_byte.at);
                try w.uint(l.offset);
            },
            .store => |s| {
                if (s.offset != y.store.offset) return w.cannot();
                try w.byte(@backingInt(s.type));
                try w.maybe(s.at, y.store.at);
                try w.uint(s.offset);
                try w.expr(s.x, y.store.x);
                try w.byte(s.bytes orelse 0);
            },
            .get_global => |g| try w.variable(g, y.get_global),
            .set_global => |s| {
                try w.variable(s.global, y.set_global.global);
                try w.expr(s.x, y.set_global.x);
            },
            .call => |k| {
                try w.call(x);
                try w.list(k.args, y.call.args);
            },
            .call_indirect => |k| {
                try w.uint(k.params.len);
                for (k.params) |v| try w.byte(@backingInt(v));
                try w.byte(if (k.result) |r| @backingInt(r) else 0xff);
                try w.expr(k.f, y.call_indirect.f);
                try w.list(k.args, y.call_indirect.args);
            },
            .drop => |z| try w.expr(z, y.drop),
            .hold => |z| try w.expr(z, y.hold),
            .grow => |z| try w.expr(z, y.grow),
            .seq => |s| {
                try w.list(s.code, y.seq.code);
                try w.expr(s.x, y.seq.x);
            },
            .pick => |k| {
                try w.byte(@backingInt(k.type));
                try w.expr(k.c, y.pick.c);
                try w.expr(k.x, y.pick.x);
                try w.expr(k.y, y.pick.y);
            },
            .select => |k| {
                try w.expr(k.x, y.select.x);
                try w.expr(k.y, y.select.y);
                try w.expr(k.c, y.select.c);
            },
            .@"if" => |i| {
                try w.expr(i.c, y.@"if".c);
                try w.list(i.then, y.@"if".then);
                try w.list(i.@"else", y.@"if".@"else");
            },
            .block => |b| {
                try w.uint(@backingInt(b.label));
                try w.byte(if (b.type) |t| @backingInt(t) else 0xff);
                try w.list(b.code, y.block.code);
            },
            .loop => |b| {
                try w.uint(@backingInt(b.label));
                try w.list(b.code, y.loop.code);
            },
            .br => |l| try w.uint(@backingInt(l)),
            .br_value => |b| {
                try w.uint(@backingInt(b.label));
                try w.expr(b.x, y.br_value.x);
            },
            .br_if => |b| {
                try w.uint(@backingInt(b.label));
                try w.expr(b.c, y.br_if.c);
            },
            .br_table => |b| {
                try w.uint(b.labels.len);
                for (b.labels) |l| try w.uint(@backingInt(l));
                try w.uint(@backingInt(b.other));
                try w.expr(b.x, y.br_table.x);
            },
            .ret => |z| try w.maybe(z, y.ret),
            .@"unreachable", .pages => {},
            .copy, .fill => |b| {
                const o = if (x.* == .copy) y.copy else y.fill;
                try w.expr(b.at, o.at);
                try w.expr(b.x, o.x);
                try w.expr(b.n, o.n);
            },
        }
    }

    fn maybe(w: *Writer, x: ?*const Expr, y: ?*const Expr) Error!void {
        if ((x == null) != (y == null)) return w.cannot();
        try w.byte(@intFromBool(x != null));
        if (x) |z| try w.expr(z, y.?);
    }

    fn bits(w: *Writer, comptime T: type, x: T, y: T) Error!void {
        if (x != y) return w.cannot();
        var all: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &all, x, .little);
        try w.out.appendSlice(w.a, &all);
    }
};

fn overridden(f: *const Function) bool {
    return f.element.flags.overridden or f.element.what.function.overrides.count() > 0;
}

const Kind = enum(u8) {
    function,
    filling,
    /// Functions without names, by number.
    inner,
    check,
    check_any,
    names,
    variable,
    arguments,
    host,
    class,
    signature,
    gom_class,
    gom_field,
    data,
    text,
    /// A function as a value.
    value,
    inner_value,
};

// Importing one

/// `Changed`: something is no longer there, or not as it was; which is in
/// `Reader.wrong`. `Broken`: the section is not one Castle wrote.
const Trouble = error{ OutOfMemory, Changed, Broken };

const Reader = struct {
    bytes: []const u8,
    at: usize = 0,
    p: *Program,
    files: *const Files,
    of: ?*Module = null,
    c: ?*Converter = null,
    wrong: []const u8 = "",

    fn byte(r: *Reader) Trouble!u8 {
        if (r.at >= r.bytes.len) return error.Broken;
        defer r.at += 1;
        return r.bytes[r.at];
    }
    fn uint(r: *Reader) Trouble!u32 {
        var x: u64 = 0;
        var shift: u6 = 0;
        while (true) : (shift += 7) {
            const b = try r.byte();
            if (shift > 28) return error.Broken;
            x |= @as(u64, b & 0x7f) << shift;
            if (b & 0x80 == 0) break;
        }
        return std.math.cast(u32, x) orelse error.Broken;
    }
    /// How many follow, each of at least a byte.
    fn many(r: *Reader) Trouble!u32 {
        const n = try r.uint();
        return if (n > r.bytes.len - r.at) error.Broken else n;
    }
    fn sint(r: *Reader) Trouble!i32 {
        var x: i64 = 0;
        var shift: u6 = 0;
        while (true) {
            const b = try r.byte();
            if (shift > 28) return error.Broken;
            x |= @as(i64, b & 0x7f) << shift;
            shift += 7;
            if (b & 0x80 != 0) continue;
            if (b & 0x40 != 0) x |= @as(i64, -1) << shift;
            return std.math.cast(i32, x) orelse error.Broken;
        }
    }
    fn take(r: *Reader, n: usize) Trouble![]const u8 {
        if (n > r.bytes.len - r.at) return error.Broken;
        defer r.at += n;
        return r.bytes[r.at..][0..n];
    }
    fn text(r: *Reader) Trouble![]const u8 {
        return r.take(try r.uint());
    }
    fn number(r: *Reader, comptime T: type) Trouble!T {
        return std.mem.readInt(T, (try r.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }
    fn is(r: *Reader, comptime T: type) Trouble!T {
        return std.enums.fromInt(T, try r.byte()) orelse error.Broken;
    }
    /// 0xff: none.
    fn val(r: *Reader) Trouble!?ir.Val {
        const b = try r.byte();
        return if (b == 0xff) null else std.enums.fromInt(ir.Val, b) orelse error.Broken;
    }

    fn changed(r: *Reader, what: []const u8) Trouble {
        r.wrong = what;
        return error.Changed;
    }

    fn element(r: *Reader) Trouble!*Element {
        const file = try r.text();
        const n = try r.many();
        if (file.len == 0) {
            if (n != 1) return error.Broken;
            const name = try r.text();
            return try r.p.global(name) orelse r.changed(name);
        }
        const f = try r.files.find(file) orelse return r.changed(file);
        var e = &f.element;
        for (0..n) |_| {
            const name = try r.text();
            const m = e.members.get(name) orelse return r.changed(name);
            e = m;
        }
        return e;
    }

    fn class(r: *Reader) Trouble!*Class {
        const from = r.at;
        const e = try r.element();
        const args = try r.types();
        const wraps: ?Type = if (try r.byte() != 0) try r.type() else null;
        const key = r.bytes[from..r.at];
        if (e.what != .class) return r.changed(e.name);
        if (e.what.class.generic() != (args.len > 0) or (args.len > 0 and args.len != e.what.class.node.type_parameters.?.len)) return r.changed(e.name);
        const k = try r.p.resolver.class(e, if (args.len > 0) args else null, .empty, false) orelse return r.changed(e.name);
        if (wraps) |t| k.wraps = t;
        if (r.of) |m| if (m.layouts.getPtr(key)) |l| if (!l.seen and !k.pending) {
            if (l.hash != try layout(r.p.a, k, r.p)) return r.changed(try k.self.internalName(r.p.a));
            l.seen = true;
        };
        return k;
    }

    fn types(r: *Reader) Trouble![]const Type {
        const all = try r.p.a.alloc(Type, try r.many());
        for (all) |*t| t.* = try r.type();
        return all;
    }

    fn @"type"(r: *Reader) Trouble!Type {
        const what = try r.byte();
        switch (what) {
            'c', 'C' => {
                const t = (try r.class()).asType();
                return if (what == 'C') t.nullable() else t;
            },
            's', 'S' => {
                const t = (try r.signature()).asType();
                return if (what == 'S') t.nullable() else t;
            },
            'n' => {
                const n = try r.type();
                const u = try r.type();
                if (!n.isNumber() or u.asUnit() == null) return error.Broken;
                return try units.numberOf(&r.p.resolver, n, u);
            },
            'u' => {
                const s = &r.p.resolver;
                var all = try units.one(s);
                for (0..try r.many()) |_| {
                    const e = try r.element();
                    const power: i8 = @bitCast(try r.byte());
                    if (e.what != .global or !e.what.global.unit) return r.changed(e.name);
                    const u = try units.declared(s, e) orelse return r.changed(e.name);
                    for (0..@abs(power)) |_| all = try units.product(s, all, u, power < 0);
                }
                return all;
            },
            '.' => {
                const n = try r.uint();
                return if (n > @backingInt(Type.f64)) error.Broken else @fromBackingInt(n);
            },
            else => return error.Broken,
        }
    }

    fn signature(r: *Reader) Trouble!*Signature {
        const params = try r.types();
        const result = try r.type();
        const this: ?Type = if (try r.byte() != 0) try r.type() else null;
        const required = try r.uint();
        const rest = try r.byte() != 0;
        if (required > params.len) return error.Broken;
        return r.p.resolver.signature(params, result, this, required, rest);
    }

    fn function(r: *Reader) Trouble!*Function {
        const s = &r.p.resolver;
        const k: ?*Class = if (try r.byte() != 0) try r.class() else null;
        const up = if (k) |x| &x.self else try r.element();
        const name = try r.text();
        const how = try r.byte();
        const args = try r.types();
        const params = try r.types();
        const result = try r.type();
        const given: ?[]const Type = if (args.len > 0) args else null;
        const found: ?*Function = found: {
            if (k) |x| if (std.mem.eql(u8, name, "constructor")) {
                if (x.constructor == null) if (r.c) |c| {
                    _ = try objects.constructor(c, x, x.prototype.node.?);
                };
                break :found x.constructor;
            };
            const e = up.members.get(name) orelse break :found null;
            switch (e.what) {
                .property => {
                    const x = try s.property(e, false) orelse break :found null;
                    break :found if (how == 1) x.getter else x.setter;
                },
                .function => |f| {
                    if (f.generic() != (given != null) or how != 0) break :found null;
                    break :found try s.function(e, given, .empty, false);
                },
                .multi => for (try dispatch.versionsOf(r.p.a, e)) |v| {
                    const f = &v.e.what.function;
                    if (v.age > 0 or v.e.parent != up or f.generic() != (given != null)) continue;
                    if (given) |g| if (g.len != f.node.type_parameters.?.len) continue;
                    const x = try s.function(v.e, given, .empty, false) orelse continue;
                    if (std.mem.eql(Type, x.signature.params, params)) break :found x;
                } else break :found null,
                else => break :found null,
            }
        };
        const f = found orelse return r.changed(name);
        if (!std.mem.eql(Type, f.signature.params, params) or f.signature.result != result) return r.changed(name);
        return f;
    }

    // Bodies

    fn vals(r: *Reader) Trouble![]const ir.Val {
        const all = try r.p.a.alloc(ir.Val, try r.many());
        for (all) |*v| v.* = try r.val() orelse return error.Broken;
        return all;
    }

    const Labels = std.AutoHashMapUnmanaged(u32, ir.Label);

    fn body(r: *Reader, f: *Function) Trouble!void {
        const c = r.c.?;
        const flags = try r.byte();
        f.flow.?.flags.returns_wrapped = flags & 1 != 0;
        f.flow.?.flags.returns_nonnull = flags & 2 != 0;
        const locals = try r.vals();
        var labels: Labels = .empty;
        const code = try r.list(&labels);
        c.functions.items[f.index.?] = .{
            .params = try c.paramsOf(f),
            .result = Converter.valOf(f.signature.result),
            .locals = locals,
            .code = code,
        };
    }

    fn list(r: *Reader, labels: *Labels) Trouble![]const *const Expr {
        const xs = try r.p.a.alloc(*const Expr, try r.many());
        for (xs) |*x| x.* = try r.expr(labels);
        return xs;
    }

    fn label(r: *Reader, labels: *Labels) Trouble!ir.Label {
        const got = try labels.getOrPut(r.p.a, try r.uint());
        if (!got.found_existing) got.value_ptr.* = r.c.?.label();
        return got.value_ptr.*;
    }

    fn op(r: *Reader) Trouble!ir.Op {
        return std.enums.fromInt(ir.Op, try r.uint()) orelse error.Broken;
    }

    fn maybe(r: *Reader, labels: *Labels) Trouble!?*const Expr {
        return if (try r.byte() != 0) try r.expr(labels) else null;
    }

    fn small(r: *Reader) Trouble!?u8 {
        const n = try r.byte();
        return if (n == 0) null else n;
    }

    fn expr(r: *Reader, l: *Labels) Trouble!*const Expr {
        const c = r.c.?;
        const m = c.m;
        const x: Expr = switch (try r.is(std.meta.Tag(Expr))) {
            .i32 => .{ .i32 = @bitCast(try r.constant()) },
            .i64 => .{ .i64 = try r.number(i64) },
            .f32 => .{ .f32 = @bitCast(try r.number(u32)) },
            .f64 => .{ .f64 = @bitCast(try r.number(u64)) },
            .get => .{ .get = try r.uint() },
            .set => .{ .set = .{ .local = try r.uint(), .x = try r.expr(l) } },
            .tee => .{ .tee = .{ .local = try r.uint(), .x = try r.expr(l) } },
            .un => .{ .un = .{ .op = try r.op(), .x = try r.expr(l) } },
            .bin => .{ .bin = .{ .op = try r.op(), .x = try r.expr(l), .y = try r.expr(l) } },
            .load => blk: {
                const of = try r.byte();
                break :blk .{ .load = .{ .type = std.enums.fromInt(ir.Val, of % types_load) orelse return error.Broken, .types = of >= types_load, .at = try r.maybe(l), .offset = try r.uint(), .bytes = try r.small(), .signed = try r.byte() != 0 } };
            },
            .load_byte => .{ .load_byte = .{ .at = try r.expr(l), .offset = try r.uint() } },
            .store => .{ .store = .{ .type = try r.is(ir.Val), .at = try r.maybe(l), .offset = try r.uint(), .x = try r.expr(l), .bytes = try r.small() } },
            .get_global => switch (try r.variable()) {
                .index => |i| .{ .get_global = i },
                .value => |v| v,
            },
            .set_global => .{ .set_global = .{ .global = switch (try r.variable()) {
                .index => |i| i,
                .value => return error.Broken,
            }, .x = try r.expr(l) } },
            .call => {
                const virtual = try r.byte() != 0;
                const f = try r.callee(virtual);
                const args = try r.list(l);
                // What every file had, left out of this program.
                return if (f) |g| m.e(.{ .call = .{ .f = g, .args = args } }) else c.trap();
            },
            .call_indirect => .{ .call_indirect = .{ .params = try r.vals(), .result = try r.val(), .f = try r.expr(l), .args = try r.list(l) } },
            .drop => .{ .drop = try r.expr(l) },
            .hold => .{ .hold = try r.expr(l) },
            .grow => .{ .grow = try r.expr(l) },
            .seq => .{ .seq = .{ .code = try r.list(l), .x = try r.expr(l) } },
            .pick => .{ .pick = .{ .type = try r.is(ir.Val), .c = try r.expr(l), .x = try r.expr(l), .y = try r.expr(l) } },
            .select => .{ .select = .{ .x = try r.expr(l), .y = try r.expr(l), .c = try r.expr(l) } },
            .@"if" => .{ .@"if" = .{ .c = try r.expr(l), .then = try r.list(l), .@"else" = try r.list(l) } },
            .block => .{ .block = .{ .label = try r.label(l), .type = try r.val(), .code = try r.list(l) } },
            .loop => .{ .loop = .{ .label = try r.label(l), .code = try r.list(l) } },
            .br => .{ .br = try r.label(l) },
            .br_value => .{ .br_value = .{ .label = try r.label(l), .x = try r.expr(l) } },
            .br_if => .{ .br_if = .{ .label = try r.label(l), .c = try r.expr(l) } },
            .br_table => table: {
                const labels = try r.p.a.alloc(ir.Label, try r.many());
                for (labels) |*to| to.* = try r.label(l);
                break :table .{ .br_table = .{ .labels = labels, .other = try r.label(l), .x = try r.expr(l) } };
            },
            .ret => .{ .ret = try r.maybe(l) },
            .@"unreachable" => .@"unreachable",
            .pages => .pages,
            .copy => .{ .copy = .{ .at = try r.expr(l), .x = try r.expr(l), .n = try r.expr(l) } },
            .fill => .{ .fill = .{ .at = try r.expr(l), .x = try r.expr(l), .n = try r.expr(l) } },
        };
        return m.e(x);
    }

    /// What a symbol says, after its kind.
    fn symbol(r: *Reader, kind: *Kind) Trouble!Reader {
        const i = try r.uint();
        const all = r.of.?.symbols;
        if (i >= all.len) return error.Broken;
        var s: Reader = .{ .bytes = all[i], .p = r.p, .files = r.files, .of = r.of, .c = r.c };
        kind.* = try s.is(Kind);
        return s;
    }

    /// Hands on what went wrong in one of `symbol`'s.
    fn within(r: *Reader, s: *const Reader, x: anytype) Trouble!@typeInfo(@TypeOf(x)).error_union.payload {
        return x catch |e| {
            r.wrong = s.wrong;
            return e;
        };
    }

    fn compiled(r: *Reader, f: *Function) Trouble!*Function {
        if (!try r.c.?.function(f)) return r.changed(f.element.name);
        return f;
    }

    fn callee(r: *Reader, virtual: bool) Trouble!?ir.Callee {
        const c = r.c.?;
        var kind: Kind = undefined;
        var s = try r.symbol(&kind);
        switch (kind) {
            .function => {
                const f = r.within(&s, s.function()) catch |e| {
                    if (e == error.Changed and std.mem.eql(u8, r.wrong, "abort")) return null;
                    return e;
                };
                _ = try r.compiled(f);
                return (if (virtual and overridden(f)) try objects.chooser(c, f) else f).callee();
            },
            .filling => {
                const f = try r.compiled(try r.within(&s, s.function()));
                const g = try c.filling(f);
                if (f.flow) |flow| g.flow.?.flags = flow.flags;
                return g.callee();
            },
            .inner => return (try r.of.?.inner(r, try s.uint())).callee(),
            .check => return .{ .func = try objects.checkOf(c, &(try r.within(&s, s.class())).self) },
            .check_any => return .{ .func = try objects.checkOf(c, try r.within(&s, s.element())) },
            .names => {
                const e = try r.within(&s, s.element());
                if (e.what != .@"enum") return r.changed(e.name);
                return .{ .func = try objects.enumNames(c, e, e.node.?) orelse return r.changed(e.name) };
            },
            .host => {
                const all = try s.text();
                var t: Reader = .{ .bytes = all, .p = r.p, .files = r.files };
                const result = try t.val();
                var params: std.ArrayList(ir.Val) = .empty;
                while (try t.val()) |v| try params.append(r.p.a, v);
                return try gom.import(c, all[t.at..], params.items, result);
            },
            else => return error.Broken,
        }
    }

    fn variable(r: *Reader) Trouble!union(enum) { index: u32, value: Expr } {
        const c = r.c.?;
        var kind: Kind = undefined;
        var s = try r.symbol(&kind);
        if (kind == .arguments) return .{ .index = try c.argumentsGlobal() };
        if (kind != .variable) return error.Broken;
        const e = try r.within(&s, s.element());
        switch (e.what) {
            .global => |*g| {
                if (!try c.ready(e, e.node.?)) return r.changed(e.name);
                return if (g.value) |v| .{ .value = v } else .{ .index = g.index };
            },
            .value => |*v| {
                try c.enumeration(e.parent.?);
                return if (v.value) |n| .{ .value = .{ .i32 = n } } else .{ .index = v.index };
            },
            else => return r.changed(e.name),
        }
    }

    fn constant(r: *Reader) Trouble!u32 {
        if (try r.byte() == 0) return @bitCast(try r.sint());
        const c = r.c.?;
        var kind: Kind = undefined;
        var s = try r.symbol(&kind);
        const over: u32 = @bitCast(try r.sint());
        const x: u32 = switch (kind) {
            .class => (try r.within(&s, s.class())).id,
            .signature => (try r.within(&s, s.signature())).id,
            .gom_class => try gom.classIndex(c, try r.within(&s, s.class())),
            .gom_field => try gom.fieldIndex(c, try propertyOf(r, try r.within(&s, s.function()))),
            .text => try objects.stringAt(c, try s.text()),
            .value => @bitCast(try objects.functionObject(c, try r.compiled(try r.within(&s, s.function())))),
            .inner_value => @bitCast(try objects.functionObject(c, try r.of.?.inner(r, try s.uint()))),
            .data => try r.of.?.segment(r, try s.uint()),
            else => return error.Broken,
        };
        return x +% over;
    }

    fn propertyOf(r: *Reader, f: *const Function) Trouble!*program.Property {
        const k = f.element.class() orelse return error.Broken;
        const name = program.nameOf(f.node.name);
        const x = k.field(name) orelse return r.changed(name);
        return if (gom.isHosted(r.p, k)) x else r.changed(f.element.name);
    }
};

/// A compiled module as it is imported.
pub const Module = struct {
    /// Its files, by their names in it, the first first.
    files: Files,
    own: []Own,
    symbols: []const []const u8 = &.{},
    data: []Segment = &.{},
    inners: []Inner = &.{},
    bodies: std.StringHashMapUnmanaged([]const u8) = .empty,
    layouts: std.StringHashMapUnmanaged(Layout) = .empty,
    /// The import that brought it.
    by: ?*const File = null,
    at: as.ast.Range = .{ .start = 0, .end = 0 },
    /// What it is imported as.
    path: []const u8,
    /// Something of it was found changed: once is enough.
    told: bool = false,

    const Own = struct { name: []const u8, simple: []const u8, text: []const u8, path: []const u8 };
    const Segment = struct { align_: u8, bytes: []const u8, moved: []const u8, at: ?u32 = null };
    const Inner = struct { bytes: []const u8, made: ?*Function = null };
    const Layout = struct { hash: u64, seen: bool = false };

    /// Null: `bytes` are no module Castle made for others to import.
    pub fn open(p: *Program, path: []const u8, bytes: []const u8) Error!?*Module {
        const found = wasm.custom(bytes, section) orelse return null;
        return read(p, path, found) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.Broken, error.Changed => null,
        };
    }

    fn read(p: *Program, path: []const u8, bytes: []const u8) Trouble!?*Module {
        const a = p.a;
        const m = try a.create(Module);
        const folder = program.folderOf(path);
        m.* = .{ .files = .{ .p = p, .folder = folder, .own = &.{} }, .own = &.{}, .path = path };
        var r: Reader = .{ .bytes = bytes, .p = p, .files = &m.files };
        if (try r.uint() != form) return null;
        if (try r.uint() != @as(u32, @intCast(@backingInt(p.runtime)))) return null;
        m.own = try a.alloc(Own, try r.many());
        const names = try a.alloc(Files.Own, m.own.len);
        for (m.own, names, 0..) |*o, *n, i| {
            o.* = .{ .name = try r.text(), .simple = try r.text(), .text = try r.text(), .path = undefined };
            o.path = if (i == 0) path else if (std.mem.startsWith(u8, o.name, "~lib/")) o.name else try joined(a, folder, o.name);
            n.* = .{ .name = o.name, .file = null };
        }
        m.files.own = names;
        const symbols = try a.alloc([]const u8, try r.many());
        for (symbols) |*s| s.* = try r.text();
        m.symbols = symbols;
        m.data = try a.alloc(Segment, try r.many());
        for (m.data) |*d| {
            d.* = .{ .align_ = try r.byte(), .bytes = try r.text(), .moved = undefined };
            const from = r.at;
            for (0..try r.many()) |_| {
                _ = try r.uint();
                if (try r.byte() != 0) _ = try r.uint();
                _ = try r.sint();
            }
            d.moved = r.bytes[from..r.at];
        }
        m.inners = try a.alloc(Inner, try r.many());
        for (m.inners) |*x| x.* = .{ .bytes = try r.text() };
        for (0..try r.many()) |_| {
            const key = try r.text();
            try m.bodies.put(a, key, try r.text());
        }
        for (0..try r.many()) |_| {
            const key = try r.text();
            try m.layouts.put(a, key, .{ .hash = try r.number(u64) });
        }
        return m;
    }

    /// Its file at `path`, as the program has files, if there is one.
    pub fn fileAt(m: *Module, p: *Program, path: []const u8) Error!?*File {
        for (m.own, 0..) |o, i| {
            const same = std.mem.eql(u8, o.path, path) or (i == 0 and std.mem.eql(u8, try joined(p.a, m.files.folder, o.name), path));
            if (!same) continue;
            const names = @constCast(m.files.own);
            if (names[i].file) |f| return f;
            const f = try p.parseLinked(o.path, o.text, m, o.simple);
            names[i].file = f;
            return f;
        }
        return null;
    }

    /// Gives `f` the body kept for it. False: there is none, and it is to be
    /// compiled as any other.
    pub fn compile(m: *Module, c: *Converter, f: *Function) Error!bool {
        const a = c.a;
        var key: Bytes = .empty;
        if (!try (Names{ .a = a, .files = &m.files, .out = &key }).function(f)) return false;
        const bytes = m.bodies.get(key.items) orelse return false;
        try c.begin(f);
        const outer = c.enter(f);
        c.space = null;
        var r: Reader = .{ .bytes = bytes, .p = c.p, .files = &m.files, .of = m, .c = c };
        r.body(f) catch |e| try m.troubled(c, f, e, r.wrong);
        c.flow = outer.flow;
        c.type = outer.type;
        c.file = outer.file;
        c.space = outer.space;
        return true;
    }

    fn troubled(m: *Module, c: *Converter, f: *const Function, e: Trouble, what: []const u8) Error!void {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        c.functions.items[f.index.?].code = try c.m.list(&.{try c.trap()});
        if (m.told) return;
        m.told = true;
        try c.p.report(m.by.?, .module_changed, m.at, &.{ if (what.len > 0) what else try f.self.internalName(c.a), m.path });
    }

    fn inner(m: *Module, by: *Reader, i: u32) Trouble!*Function {
        if (i >= m.inners.len) return error.Broken;
        const x = &m.inners[i];
        if (x.made) |f| return f;
        const c = by.c.?;
        const p = c.p;
        var r: Reader = .{ .bytes = x.bytes, .p = p, .files = &m.files, .of = m, .c = c };
        const s = try by.within(&r, r.signature());
        const file = c.file;
        const at = file.tree.?.root;
        const name = try c.a.create(Node);
        name.* = .{ .range = at.range.atEnd(), .data = .{ .identifier = .{ .text = "", .quoted = false } } };
        const e = try c.a.create(Element);
        e.* = .{
            .node = name,
            .name = try std.fmt.allocPrint(c.a, "{s}|{d}", .{ m.own[0].simple, i }),
            .parent = &file.element,
            .file = file,
            .what = .{ .function = try p.prototype(try p.synthetic(name, .{}, &.{}, &.{}, try p.omitted(name.range), name.range)) },
        };
        const f = try p.resolver.newFunction(e, null, .empty, s, "");
        x.made = f;
        try c.begin(f);
        try by.within(&r, r.body(f));
        return f;
    }

    fn segment(m: *Module, by: *Reader, i: u32) Trouble!u32 {
        if (i >= m.data.len) return error.Broken;
        const x = &m.data[i];
        if (x.at) |at| return at;
        const c = by.c.?;
        var at = std.mem.alignForward(u64, c.memory, 16) + x.align_;
        if (at >= c.memory + 16) at -= 16;
        const bytes = try c.a.dupe(u8, x.bytes);
        try c.data.append(c.a, .{ .at = @intCast(at), .bytes = bytes });
        c.memory = at + bytes.len;
        x.at = @intCast(at);
        var r: Reader = .{ .bytes = x.moved, .p = c.p, .files = &m.files, .of = m, .c = c };
        for (0..try r.many()) |_| {
            const to = try r.uint();
            const v = try by.within(&r, r.constant());
            if (to + 4 > bytes.len) return error.Broken;
            std.mem.writeInt(u32, bytes[to..][0..4], v, .little);
        }
        return x.at.?;
    }
};
