//! The units of what a module's functions take and give, written into it:
//! Wasm itself only says f64 (Mnemopyx, 2026-12-25; design:
//! https://claude.ai/artifact/SB74SXMKEJoh5jbqkF9w6R, "Units across calls").
//! They are in a custom section, `castle.types`, which runtimes that do not
//! know it pass over. It has a line for each function, imported or exported,
//! with a unit in its signature; a module without any has no section. The
//! host's half is `calls.zig`.
//!
//!     unit hand 0.1016 m^1
//!     import host.grain -> f64<mm>
//!     export area f64<mm> f64<mm> -> f64<mm²>
//!     export near f64<mm> i32? -> void
//!     version area area(f64<mm>,f64<mm>)
//!
//! - Units are by gom4z's symbols; one the program declares is told first,
//!   with its size in coherent SI and its kind.
//! - `?` is after what may be left out.
//! - `version`: of several versions of a function, one export each, that
//!   this is one, whether any has units or not.
//! - `object` is a reference; `Array<f64<mm>>` one to an array of those.
//! - In names a space, a control character and `\` are `\` and two hex
//!   digits, and so is a `.` in the name of an import's module.

const std = @import("std");
const Allocator = std.mem.Allocator;
const types = @import("types.zig");
const class = @import("class.zig");
const program = @import("program.zig");
const units = @import("units.zig");
const Type = types.Type;
const Error = Allocator.Error;

pub const section = "castle.types";

/// What was written so far of a module's.
pub const Made = struct {
    declared: std.AutoArrayHashMapUnmanaged(*const units.Base, void) = .empty,
    lines: std.ArrayList(u8) = .empty,

    pub fn text(m: *const Made, a: Allocator) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (m.declared.keys()) |u| {
            try out.print(a, "unit {s} {d}", .{ u.name, u.size });
            inline for (@typeInfo(@TypeOf(u.dim)).@"struct".field_names) |n| {
                const power = @field(u.dim, n);
                if (power != 0) try out.print(a, " {s}^{d}", .{ n, power });
            }
            try out.append(a, '\n');
        }
        try out.appendSlice(a, m.lines.items);
        return out.items;
    }

    pub fn import(m: *Made, p: *program.Program, module: []const u8, name: []const u8, s: *const class.Signature) Error!void {
        if (!try told(p, s)) return;
        try m.lines.appendSlice(p.a, "import ");
        try write(&m.lines, p.a, module, true);
        try m.lines.append(p.a, '.');
        try write(&m.lines, p.a, name, false);
        try m.signature(p, s);
    }
    /// `version`: it is one of those of the function of this name.
    pub fn exported(m: *Made, p: *program.Program, name: []const u8, s: *const class.Signature, version: ?[]const u8) Error!void {
        if (version == null and !try told(p, s)) return;
        try m.lines.appendSlice(p.a, "export ");
        try write(&m.lines, p.a, name, false);
        try m.signature(p, s);
        const of = version orelse return;
        try m.lines.appendSlice(p.a, "version ");
        try write(&m.lines, p.a, of, false);
        try m.lines.append(p.a, ' ');
        try write(&m.lines, p.a, name, false);
        try m.lines.append(p.a, '\n');
    }

    fn signature(m: *Made, p: *program.Program, s: *const class.Signature) Error!void {
        const out = &m.lines;
        if (s.this != null) try out.appendSlice(p.a, " object");
        for (s.params, 0..) |t, i| {
            try out.append(p.a, ' ');
            try m.one(p, t);
            if (i >= s.required) try out.append(p.a, '?');
        }
        try out.appendSlice(p.a, " -> ");
        try m.one(p, s.result);
        try out.append(p.a, '\n');
    }

    fn one(m: *Made, p: *program.Program, t: Type) Error!void {
        const out = &m.lines;
        if (try elementOf(p, t)) |e| {
            try out.appendSlice(p.a, "Array<");
            try m.one(p, e);
            return out.append(p.a, '>');
        }
        if (t.isReference()) return out.appendSlice(p.a, "object");
        try out.appendSlice(p.a, @tagName(t.plain()));
        const u = (t.unit() orelse return).asUnit().?;
        for (u.factors) |f| if (f.of.symbol == null) try m.declared.put(p.a, f.of, {});
        try out.print(p.a, "<{s}>", .{try u.symbol(p.a)});
    }
};

fn told(p: *program.Program, s: *const class.Signature) Error!bool {
    for (s.params) |t| if (t.unit() != null or try elementOf(p, t) != null) return true;
    return s.result.unit() != null or try elementOf(p, s.result) != null;
}

/// What an array of numbers with a unit holds.
fn elementOf(p: *program.Program, t: Type) Error!?Type {
    const k = t.class() orelse return null;
    const of = k.arguments orelse return null;
    if (of.len != 1 or of[0].unit() == null) return null;
    return if (k.madeOf(try p.classNamed("Array"))) of[0] else null;
}

fn write(out: *std.ArrayList(u8), a: Allocator, name: []const u8, dots: bool) Error!void {
    for (name) |b| {
        if (b <= ' ' or b == '\\' or b == 127 or (dots and b == '.')) try out.print(a, "\\{x:0>2}", .{b}) else try out.append(a, b);
    }
}
