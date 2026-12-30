//! Compiled modules imported by others: `modules.zig`.

const std = @import("std");
const castle = @import("castle");
const Running = @import("run.zig").Running;
const testing = std.testing;
const Out = std.Io.Writer.Allocating;

/// Files, some of them compiled.
const Shelf = struct {
    arena: std.heap.ArenaAllocator = .init(testing.allocator),
    files: std.StringHashMapUnmanaged([]const u8) = .empty,
    out: Out = .init(testing.allocator),
    /// What reads them saw no source of what is compiled.
    options: castle.Options = .{},

    fn deinit(s: *Shelf) void {
        s.out.deinit();
        s.arena.deinit();
    }
    fn read(context: ?*anyopaque, a: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error!?[]const u8 {
        const s: *Shelf = @ptrCast(@alignCast(context.?));
        return try a.dupe(u8, s.files.get(path) orelse return null);
    }
    fn reader(s: *Shelf) castle.Reader {
        return .{ .context = s, .read = read };
    }
    /// `text` compiled as `name`, and only that kept.
    fn library(s: *Shelf, name: []const u8, text: []const u8) !void {
        const a = s.arena.allocator();
        var made = try castle.compile(testing.allocator, text, .{ .name = name, .reader = s.reader(), .library = true });
        defer made.deinit();
        try made.tell(&s.out.writer);
        const w = made.wasm orelse return testing.expectEqualStrings("", s.out.written());
        // It runs by itself too.
        if (try Running.start(testing.allocator, testing.io, w, made.gom, .{}, &s.out.writer)) |r| r.end();
        try s.files.put(a, try std.fmt.allocPrint(a, "{s}.wasm", .{name}), try a.dupe(u8, w));
    }
    fn says(s: *Shelf, text: []const u8, expected: []const u8) !void {
        for ([_]bool{ false, true }) |optimize| {
            s.out.clearRetainingCapacity();
            var made = try castle.compile(testing.allocator, text, .{ .reader = s.reader(), .optimize = optimize });
            defer made.deinit();
            for (made.problems) |p| try s.out.writer.print("{f}\n", .{p});
            if (made.wasm) |w| if (try Running.start(testing.allocator, testing.io, w, made.gom, .{}, &s.out.writer)) |r| r.end();
            try testing.expectEqualStrings(expected, s.out.written());
        }
    }
};

const curves =
    \\import { mm, Length, convert, inch } from "gom4z";
    \\const names: string[] = ["line", "arc"];
    \\let made = 0;
    \\const table = memory.data<u8>([1, 2, 3]);
    \\enum Kind { Line, Arc }
    \\function secret(x: f64): f64 {
    \\  const halve = (y: f64): f64 => y / 2;
    \\  return halve(x) * load<u8>(table + 1);
    \\}
    \\@reflect export abstract class Curve {
    \\  constructor(public name: string) { made++; }
    \\  abstract length(): f64;
    \\  describe(): string { return this.name + " " + this.length().toString(); }
    \\  twice(): string { return this.describe() + "|" + this.describe(); }
    \\  get long(): bool { return this.length() > 10; }
    \\}
    \\@reflect export class Line extends Curve {
    \\  parts: Line[] = [];
    \\  constructor(public x: f64, public y: f64) { super(names[Kind.Line]); }
    \\  length(): f64 { return secret(Math.hypot(this.x, this.y)); }
    \\  add(l: Line): this { this.parts.push(l); return this; }
    \\}
    \\export function count(): i32 { return made; }
    \\export function largest<T extends Curve>(all: T[]): T {
    \\  let best = all[0];
    \\  for (let i = 1; i < all.length; i++) if (all[i].length() > best.length()) best = all[i];
    \\  return best;
    \\}
    \\export function wide(x: Length): Length { return x + convert<mm>(1 * inch); }
    \\@multi export function join(a: Line, b: Line): string { return "lines " + a.describe() + (b instanceof Line).toString(); }
    \\@multi export function join(a: Curve, b: Curve): string { return "curves"; }
    \\console.log("curves are here");
;

const spiral =
    \\import { Curve, Line, join } from "./curves";
    \\@reflect export class Spiral extends Curve {
    \\  constructor(public turns: f64) { super("spiral"); }
    \\  length(): f64 { return this.turns * 100; }
    \\  describe(): string { return "~" + super.describe(); }
    \\}
    \\@multi export function join(a: Line, b: Spiral): string { return "line to spiral, " + b.describe(); }
    \\@operator("+") export function add(a: Spiral, b: Spiral): Spiral { return new Spiral(a.turns + b.turns); }
;

test "modules: imported without their source" {
    var s: Shelf = .{};
    defer s.deinit();
    try s.library("curves", curves);
    try testing.expectEqualStrings("curves are here\n", s.out.written());
    // What functions do is not there as text.
    const w = s.files.get("curves.wasm").?;
    for ([_][]const u8{ "halve", "hypot(", "made++", "this.describe() +" }) |x| if (std.mem.indexOf(u8, w, x)) |i| {
        std.debug.print("{s}: {s}\n", .{ x, w[i -| 200 .. @min(w.len, i + 60)] });
        return error.Found;
    };
    try testing.expect(std.mem.indexOf(u8, w, "function largest<T extends Curve>(all: T[]): T {\n  let best") != null);
    try s.says(
        \\import { Curve, Line, count, largest, wide, join } from "./curves";
        \\import { mm } from "gom4z";
        \\const l = new Line(6, 8);
        \\console.log([l.describe(), l.twice(), l.long.toString(), count().toString()].join(", "));
        \\@reflect class Mine extends Curve { length(): f64 { return 11; } describe(): string { return "mine: " + super.describe(); } }
        \\const m = new Mine("m");
        \\console.log([m.twice(), m.long.toString(), largest<Curve>([l, m]).name, count().toString()].join(", "));
        \\console.log(`${wide(2 * mm)} ${join(l, l)} ${join(l, m)} ${l.add(l).add(new Line(3, 4)).parts.length}`);
        \\for (let i = 0; i < 100000; i++) l.parts[1] = new Line(i, i);
        \\console.log(l.parts[1].describe());
    ,
        \\curves are here
        \\line 10.0, line 10.0|line 10.0, false, 1
        \\mine: m 11.0|mine: m 11.0, true, m, 2
        \\27.4 lines line 10.0true curves 2
        \\line 141419.94202374714
        \\
    );
}

test "modules: a chain of them, and what each adds" {
    var s: Shelf = .{};
    defer s.deinit();
    try s.library("lib/curves", curves);
    try s.library("lib/spiral", spiral);
    try s.says(
        \\import { join, Spiral } from "./lib/spiral";
        \\import { Curve, Line, largest } from "./lib/curves";
        \\const a = new Line(6, 8), b = new Spiral(2) + new Spiral(1);
        \\console.log(join(a, b) + "; " + join(a, a) + "; " + join(b, a));
        \\const all: Curve[] = [a, b];
        \\console.log(all.map<string>(x => x.twice()).join(", ") + " " + largest(all).name + (all[1] instanceof Spiral).toString() + (all[0] instanceof Spiral).toString());
    ,
        \\curves are here
        \\line to spiral, ~spiral 300.0; lines line 10.0true; curves
        \\line 10.0|line 10.0, ~spiral 300.0|~spiral 300.0 spiraltruefalse
        \\
    );
}

test "modules: what stands for a method, and what does not" {
    var s: Shelf = .{};
    defer s.deinit();
    try s.library("shapes",
        \\@reflect export interface Named { name(): string; }
        \\@reflect export class A {
        \\  n(): string { return "A"; }
        \\  get g(): i32 { return 1; }
        \\  opt(x: i32 = this.g + 1, y: i32 = 3): string { return this.n() + x.toString() + y.toString(); }
        \\  all(): string { return this.opt() + this.opt(7) + this.n(); }
        \\  call(): string { const f = (a: A): string => a.n(); return f(this); }
        \\}
        \\@reflect export class B extends A {
        \\  up(): string { return super.n() + this.n() + super.opt(); }
        \\}
        \\export function told(a: A): string { return a instanceof Named ? changetype<Named>(a).name() : "none"; }
        \\export function check(a: i32): void {
        \\  assert(a > 0,
        \\    "more than that"); }
        \\
    );
    try testing.expectEqualStrings("", s.out.written());
    try s.says(
        \\import * as shapes from "./shapes";
        \\import { A, B, Named, told } from "./shapes";
        \\@reflect class C extends B implements Named { n(): string { return "C"; } get g(): i32 { return 5; } name(): string { return "c"; } }
        \\console.log([new B().up(), new B().all(), new B().call(), told(new B())].join(" "));
        \\console.log([new C().up(), new C().all(), new C().call(), told(new C())].join(" "));
        \\shapes.check(1);
        \\shapes.check(0);
    ,
        \\AAA23 A23A73A A none
        \\ACC63 C63C73C C c
        \\Stopped: more than that (shapes.ts, line 14, column 3)
        \\
    ,
    );
}

test "modules: fields the host has, across them" {
    var s: Shelf = .{};
    defer s.deinit();
    try s.library("base",
        \\import { $prop, $derived, mm, Length, inch } from "gom4z";
        \\@unit export const hand = 4 * inch;
        \\@reflect export class Plate {
        \\  width: Length = $prop(60 * mm, 10 * mm, 200 * mm); note: string = "plain";
        \\  half: Length = $derived(this.width / 2);
        \\  set(w: Length): void { this.width = w; }
        \\  span(): Length { return this.half + this.width; }
        \\  tall(x: f64<hand>): f64<hand> { return x + 1 * hand; }
        \\}
    );
    try testing.expectEqualStrings("", s.out.written());
    var made = try castle.compile(testing.allocator,
        \\import { Plate, hand } from "./base";
        \\import { $derived, $prop, mm, Length, convert } from "gom4z";
        \\@reflect export class Wide extends Plate { more: Length = $prop(5 * mm); all: Length = $derived(this.span() + this.more); }
        \\const w = new Wide();
        \\w.set(100 * mm);
        \\console.log(`${w.all} ${w.note} ${convert<mm>(w.tall(2 * hand))}`);
    , .{ .reader = s.reader() });
    defer made.deinit();
    try made.tell(&s.out.writer);
    const r = (try Running.start(testing.allocator, testing.io, made.wasm.?, made.gom, .{}, &s.out.writer)).?;
    defer r.end();
    const g = &r.gom;
    const p = try g.create(1);
    try g.set(p, g.field(p, "width").?, "2 in");
    try g.show(p, g.field(p, "all").?, &s.out.writer);
    try testing.expectError(error.OutOfRange, g.set(p, g.field(p, "width").?, "300 mm"));
    try testing.expectEqualStrings("155.0 plain 304.79999999999998\n81.2 mm", s.out.written());
}

test "modules: what cannot be imported" {
    var s: Shelf = .{};
    defer s.deinit();
    try s.library("a",
        \\class Own { x: i32 = 1; }
        \\@reflect export class Point { constructor(public x: f64, public y: f64) {} far(): f64 { return this.x + this.y; } @inline near(): f64 { return 1; } }
        \\export function own(): Own { return new Own(); }
        \\export function many(all: Own[] | null): void {}
        \\export { Own };
        \\export enum E { A, B }
        \\export const size = 4, some: Own | null = null;
    );
    try testing.expectEqualStrings("", s.out.written());
    try s.library("b",
        \\import { Point } from "./a";
        \\export function flip(p: Point): Point { return new Point(p.y, p.x); }
    );
    try testing.expectEqualStrings("", s.out.written());
    try s.says(
        \\import { Own, own, many, E, size, some, Point } from "./a";
        \\@reflect class Q extends Point { near(): f64 { return 2; } }
    ,
        \\'near' is made part of what calls it in 'a', which is compiled already, so nothing can stand for it here.
        \\'Own' is not marked '@reflect', so files that 'a' was not compiled with cannot import it.
        \\'own' has 'Own' in its type, which is not marked '@reflect', so files that 'a' was not compiled with cannot import it.
        \\'many' has 'Own' in its type, which is not marked '@reflect', so files that 'a' was not compiled with cannot import it.
        \\'some' has 'Own' in its type, which is not marked '@reflect', so files that 'a' was not compiled with cannot import it.
        \\
    );
    const use = "import { flip } from \"./b\";\nimport { Point } from \"./a\";\nconsole.log(flip(new Point(1, 2)).x.toString());";
    try s.says(use, "2.0\n");
    // It has a field more now.
    try s.library("a", "@reflect export class Point { z: f64 = 0; constructor(public x: f64, public y: f64) {} }");
    try s.says(use, "'a/Point' is not as it was when 'b' was compiled: compile 'b' again.\n");
    try s.library("b", "import { Point } from \"./a\";\nexport function flip(p: Point): Point { return new Point(p.y, p.x); }");
    try s.says(use, "2.0\n");
    // No module for that.
    var plain = try castle.compile(testing.allocator, "export let x = 1;", .{});
    defer plain.deinit();
    try s.files.put(s.arena.allocator(), "c.wasm", plain.wasm.?);
    try s.says("import { x } from \"./c\";", "'c.wasm' was not compiled for other files to import, or by another Castle or for another runtime: compile it with 'castle --library'.\n");
    // Nor does one that is damaged stop the compiler.
    const whole = s.files.get("a.wasm").?;
    const a = s.arena.allocator();
    var random: std.Random.DefaultPrng = .init(1);
    for (0..60) |_| {
        const bad = try a.dupe(u8, whole);
        const from = std.mem.indexOf(u8, bad, "castle.module").? + 13;
        for (0..3) |_| bad[random.random().intRangeLessThan(usize, from, bad.len)] = random.random().int(u8);
        try s.files.put(a, "a.wasm", bad);
        var made = try castle.compile(testing.allocator, use, .{ .reader = s.reader() });
        made.deinit();
    }
}
