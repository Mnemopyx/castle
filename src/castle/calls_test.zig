//! Calls between a host and a program, with units.

const std = @import("std");
const c = @import("wamr");
const castle = @import("castle");
const units = @import("gom4z").units;
const wamr = @import("wamr.zig");
const calls = @import("calls.zig");
const Running = @import("run.zig").Running;
const Number = units.Number;
const Mm = Number(f64, "mm");
const Mm2 = Number(f64, "mm²");
const In = Number(f64, "in");
const gpa = std.testing.allocator;
const expectError = std.testing.expectError;

fn expectQuantity(v: f64, unit: units.Unit, q: units.Quantity) !void {
    try std.testing.expectApproxEqAbs(v, q.v, 1e-9);
    try std.testing.expectEqual(unit, q.unit);
}

const Program = struct {
    made: castle.Compiled,
    out: std.Io.Writer.Allocating,
    r: ?*Running,

    fn start(source: []const u8, given: []const calls.Given) !*Program {
        const p = try gpa.create(Program);
        p.* = .{ .made = try castle.compile(gpa, source, .{ .optimize = true }), .out = .init(gpa), .r = null };
        errdefer p.end();
        try p.made.tell(&p.out.writer);
        try std.testing.expectEqualStrings("", p.out.written());
        p.r = try Running.startWith(gpa, std.testing.io, p.made.wasm.?, p.made.gom, given, &p.out.writer);
        return p;
    }
    fn end(p: *Program) void {
        if (p.r) |r| r.end();
        p.out.deinit();
        p.made.deinit();
        gpa.destroy(p);
    }
};

test "calls: units across them" {
    const p = try Program.start(
        \\import { mm, inch, Mul, $prop } from "gom4z";
        \\@unit export const hand = 4 * inch;
        \\export function area(w: f64<mm>, h: f64<mm>): f64<Mul<mm, mm>> { return w * h; }
        \\export function plain(n: f64): f64 { return n + 1; }
        \\export function high(n: i32): f64<hand> { return n * hand; }
        \\export function steps(n: u8<mm>, by: f64<mm> = 2 * mm): i32 { return <i32>((n as f64) / (by as f64)); }
        \\export function total(all: f64<mm>[]): f64<mm> { return all[0]; }
        \\export function stops(w: f64<mm>): f64<mm> { if (w > 1 * mm) throw new Error("too wide"); return w; }
        \\@multi export function size(w: f64<mm>): f64<mm> { return 2 * w; }
        \\@multi export function size(w: f64<inch>): f64<inch> { return 3 * w; }
        \\@multi export function size(w: f64): f64 { return 4 * w; }
    , &.{});
    defer p.end();
    const r = p.r.?;

    // Found by name, with quantities.
    const area = try r.function("area", &.{});
    const mm2 = try units.parseUnit("mm²");
    try expectQuantity(2400, mm2, try area.call(&.{ .of(60, units.mm), .of(40, units.mm) }, .exact));
    try expectError(error.WrongUnit, area.call(&.{ .of(1, units.inch), .of(40, units.mm) }, .exact));
    try expectQuantity(1016, mm2, try area.call(&.{ .of(1, units.inch), .of(40, units.mm) }, .convert));
    try expectError(error.DimensionMismatch, area.call(&.{ .of(1, try units.parseUnit("kg")), .of(40, units.mm) }, .convert));
    try expectError(error.WrongUnit, area.call(&.{ .of(1, .one), .of(40, units.mm) }, .exact));
    try expectError(error.WrongCount, area.call(&.{.of(1, units.mm)}, .exact));
    try expectQuantity(3, .one, try (try r.function("plain", &.{})).call(&.{.of(2, .one)}, .exact));
    const high = try (try r.function("high", &.{})).call(&.{.of(3, .one)}, .exact);
    try std.testing.expectEqualStrings("hand", high.unit.symbol());
    try std.testing.expectApproxEqAbs(304.8, try high.in(units.mm), 1e-9);
    try expectError(error.NoSuchFunction, r.function("none", &.{}));
    try expectError(error.NotANumber, (try r.function("total", &.{})).call(&.{.of(1, units.mm)}, .exact));

    // What may be left out; numbers that an argument cannot be.
    const steps = try r.function("steps", &.{});
    try expectQuantity(5, .one, try steps.call(&.{.of(10, units.mm)}, .exact));
    try expectQuantity(2, .one, try steps.call(&.{ .of(10, units.mm), .of(5, units.mm) }, .exact));
    try expectError(error.BadNumber, steps.call(&.{.of(1.5, units.mm)}, .exact));
    try expectError(error.BadNumber, steps.call(&.{.of(256, units.mm)}, .exact));

    // Of several versions, the one that takes this.
    try expectQuantity(2, units.mm, try (try r.function("size", &.{units.mm})).call(&.{.of(1, units.mm)}, .exact));
    try expectQuantity(3, units.inch, try (try r.function("size", &.{units.inch})).call(&.{.of(1, units.inch)}, .exact));
    try expectQuantity(4, .one, try (try r.function("size", &.{.one})).call(&.{.of(1, .one)}, .exact));
    try expectError(error.NoSuchFunction, r.function("size", &.{mm2}));

    // Known as the host is compiled: checked when it is found.
    const known = try r.typed(fn (Mm, Mm) Mm2, "area");
    try std.testing.expectEqual(2400, (try known.call(.{ Mm.of(60), Mm.of(40) })).v);
    try expectError(error.WrongSignature, r.typed(fn (In, Mm) Mm2, "area"));
    try expectError(error.WrongSignature, r.typed(fn (f64, f64) f64, "area"));
    try expectError(error.WrongSignature, r.typed(fn (Mm) f64, "plain"));
    try std.testing.expectEqual(3, try (try r.typed(fn (f64) f64, "plain")).call(.{2}));
    try std.testing.expectEqual(3, (try (try r.typed(fn (In) In, "size")).call(.{In.of(1)})).v);
    try std.testing.expectEqual(5, try (try r.typed(fn (Number(u8, "mm"), Mm) i32, "steps")).call(.{ Number(u8, "mm").of(10), Mm.of(2) }));

    // One that stops says why, and the next call goes on.
    const stops = try r.function("stops", &.{});
    try expectError(error.Stopped, stops.call(&.{.of(2, units.mm)}, .exact));
    try r.stopped();
    try std.testing.expect(std.mem.startsWith(u8, p.out.written(), "Stopped: too wide"));
    try expectQuantity(1, units.mm, try stops.call(&.{.of(1, units.mm)}, .exact));
}

test "calls: what the host gives must be what the program takes it for" {
    const host = struct {
        fn grain(_: c.wasm_exec_env_t, slots: [*c]u64) callconv(.c) void {
            slots[0] = @bitCast(@as(f64, 0.5));
        }
        var all = [_]c.NativeSymbol{.{ .symbol = "grain", .func_ptr = @ptrCast(@constCast(&grain)), .signature = "()F", .attachment = null }};
    };
    try std.testing.expect(wamr.start());
    defer c.wasm_runtime_destroy();
    try std.testing.expect(c.wasm_runtime_register_natives_raw("host", &host.all, host.all.len));
    defer _ = c.wasm_runtime_unregister_natives("host", &host.all);
    const source =
        \\import { mm } from "gom4z";
        \\@external("host", "grain") declare function grain(): f64<mm>;
        \\export function wide(w: f64<mm>): f64<mm> { return w + grain(); }
    ;
    const in_mm: calls.Given = .{ .module = "host", .name = "grain", .signature = try .of(fn () Mm) };
    const in_inches: calls.Given = .{ .module = "host", .name = "grain", .signature = try .of(fn () In) };
    {
        const p = try Program.start(source, &.{in_mm});
        defer p.end();
        try expectQuantity(2.5, units.mm, try (try p.r.?.function("wide", &.{})).call(&.{.of(2, units.mm)}, .exact));
    }
    {
        const p = try Program.start(source, &.{in_inches});
        defer p.end();
        try std.testing.expect(p.r == null);
        try std.testing.expectEqualStrings("Not run: it takes host.grain to be (): f64<mm>, and it is (): f64<in>\n", p.out.written());
    }
    // Who does not name units has none to do with.
    {
        const p = try Program.start("@external(\"host\", \"grain\") declare function grain(): f64; export function f(): f64 { return grain(); }", &.{in_inches});
        defer p.end();
        try std.testing.expectEqual(0.5, try (try p.r.?.typed(fn () f64, "f")).call(.{}));
        try std.testing.expect(std.mem.indexOf(u8, p.made.wasm.?, castle.types_section) == null);
    }
}
