//! Classes marked `@gom`, run: `gom.zig` and `gom_host.zig`.

const std = @import("std");
const castle = @import("castle");
const Running = @import("run.zig").Running;
const testing = std.testing;
const Out = std.Io.Writer.Allocating;

const start = "import { $prop, $state, $derived, Length, Area, Volume, Angle, mm, cm, inch, deg, rad } from \"gom4z\";\n";

/// What `source` writes, optimized and not.
fn says(source: []const u8, expected: []const u8) !void {
    const text = try std.mem.concat(testing.allocator, u8, &.{ start, source });
    defer testing.allocator.free(text);
    for ([_]bool{ false, true }) |optimize| {
        var out: Out = .init(testing.allocator);
        defer out.deinit();
        var made = try castle.compile(testing.allocator, text, .{ .optimize = optimize });
        defer made.deinit();
        try made.tell(&out.writer);
        if (made.wasm) |w| if (try Running.start(testing.allocator, testing.io, w, made.gom, &out.writer)) |r| r.end();
        try testing.expectEqualStrings(expected, out.written());
    }
}

test "gom: quantities" {
    try says(
        \\const a = mm(5), b = inch(1);
        \\console.log((a + b).toString());
        \\console.log((b - a).toString());
        \\console.log((-a * 2).toString() + ", " + (2 * a).toString() + ", " + (a / 2).toString());
        \\console.log((b / a).toString());
        \\const c: Area = a * cm(1);
        \\console.log(c.toString() + ", " + (c * a).toString() + ", " + (c / a).toString());
        \\console.log((a * a * a / (a * a)).toString());
        \\console.log(c.in(mm).toString());
        \\console.log(deg(180).in(rad).toString());
        \\console.log((cm(1) == mm(10)).toString() + " " + (cm(1) > mm(10)).toString() + " " + (a != b).toString());
        \\const none: Length | null = null;
        \\console.log((none == null).toString());
        \\let d = a; d += b; d *= 2; d /= 4;
        \\console.log(d.toString() + ", " + a.toString());
    ,
        \\30.4 mm
        \\0.8031496062992126 in
        \\-10 mm, 10 mm, 2.5 mm
        \\5.08
        \\50 mm², 250 mm³, 10 mm
        \\5 mm
        \\50.0
        \\3.141592653589793
        \\true false true
        \\true
        \\15.2 mm, 5 mm
        \\
    );
}

test "gom: derived values follow state, and are worked out only then" {
    try says(
        \\let runs = 0;
        \\function counted(x: i32): i32 { runs++; return x; }
        \\@gom class A {
        \\  n: i32 = $state(2);
        \\  other: i32 = $state(1);
        \\  small: u8 = $state(250);
        \\  big: i64 = $state(-5000000000);
        \\  less: f32 = $state(0.5);
        \\  yes: bool = $state(true);
        \\  plain: i16 = -7;
        \\  twice: i32 = $derived(counted(this.n * 2));
        \\  even: bool = $derived(this.twice % 4 == 0);
        \\  word: string = $derived(this.even ? "even" : "odd");
        \\}
        \\const a = new A();
        \\console.log(a.twice.toString() + a.word + a.twice.toString() + " " + runs.toString());
        \\a.n++;
        \\console.log(a.word + a.twice.toString() + " " + runs.toString());
        \\a.other = 5; a.n = 3;
        \\console.log(a.twice.toString() + " " + runs.toString());
        \\a.small += 10; a.big *= 2; a.less /= 2; a.yes = !a.yes; a.plain--;
        \\console.log([a.small.toString(), a.big.toString(), a.less.toString(), a.yes.toString(), a.plain.toString()].join(" "));
    ,
        \\4even4 1
        \\odd6 2
        \\6 2
        \\4 -10000000000 0.25 false -8
        \\
    );
}

test "gom: objects in objects, classes above, text the collector leaves alone" {
    try says(
        \\@gom class Point { x: f64 = $state(1); constructor(x: f64) { this.x = x; } name: string = $state("p"); }
        \\@gom class Line { a: Point = $state(new Point(1)); b: Point | null = $state(null);
        \\  span: f64 = $derived(this.b ? this.b!.x - this.a.x : -1);
        \\  far: Point = $derived(this.b && this.b!.x > this.a.x ? this.b! : this.a); }
        \\@gom class Named extends Line { label: string = $state("one"); note: string | null = null;
        \\  all: string = $derived(this.label + " " + this.span.toString()); }
        \\const l = new Named();
        \\console.log(l.all);
        \\const p = new Point(4);
        \\l.b = p;
        \\console.log(l.all + " " + (l.far == p).toString() + " " + (l.b === p).toString());
        \\p.x = 0.5;
        \\console.log(l.all + " " + (l.far === l.a).toString() + " " + (l instanceof Line).toString());
        \\for (let i = 0; i < 20000; i++) { l.label = "n" + i.toString(); if (i % 1000 == 0) l.all; }
        \\__collect();
        \\l.note = "kept" + l.label;
        \\__collect();
        \\for (let i = 0; i < 1000; i++) new Array<i32>(100);
        \\console.log(l.all + " " + l.note! + " " + p.name);
    ,
        \\one -1.0
        \\one 3.0 true true
        \\one -0.5 true true
        \\n19999 -0.5 keptn19999 p
        \\
    );
}

test "gom: what stops a program" {
    const A = "@gom class A { w: Length = $prop(mm(5), mm(1), mm(9)); n: i32 = $state(0); bad: i32 = $derived(broken(this)); loop: i32 = $derived(this.loop2); loop2: i32 = $derived(this.loop); zero: i32 = $derived(1 / this.n); }\nfunction broken(a: A): i32 { a.n = 5; return 1; }\nconst a = new A();";
    try says(A ++ "a.w = cm(1);", "Stopped: w: 1 cm is not in 1 mm to 9 mm\n");
    try says(A ++ "a.bad;", "Stopped: a $derived (bad) cannot write state: n\n");
    try says(A ++ "a.loop;", "Stopped: loop depends on itself\n");
    try says(A ++ "a.zero;", "Stopped: integer divide by zero\n");
    try says("@gom class A { w: i32 = $prop(5, 6); }\nnew A();", "Stopped: w: 5 is not in 6 or more\n");
}

test "gom: what is not compiled" {
    for ([_][2][]const u8{
        .{ "class A { n: i32 = $state(1); }\nnew A();", "'$state' gives a field of a class marked '@gom' its value; it means nothing elsewhere." },
        .{ "let n = $derived(1);", "'$derived' gives a field of a class marked '@gom' its value; it means nothing elsewhere." },
        .{ "class A {}\n@gom class B extends A {}\nnew B();", "'B' is marked '@gom' and 'A' is not: one can only extend the other if both are." },
        .{ "@gom class A { n: i32 = $state(1); m: i32 = $derived(this.n = 2); }\nnew A();", "What a '$derived' is worked out by cannot write state: 'n'." },
        .{ "@gom class A { n: i32 = $derived(1); }\nnew A().n = 2;", "Cannot assign to 'main/A#n' because it is a constant or a read-only property." },
        .{ "@gom class A { w: Length = $prop(5); }\nnew A();", "Type 'i32' is not assignable to type '~lib/gom4z/Length'." },
        .{ "mm(1) + deg(1);", "Type '~lib/gom4z/Angle' is not assignable to type '~lib/gom4z/Length'." },
        .{ "mm(1) * deg(1);", "Operator '*' cannot be applied to types '~lib/gom4z/Length' and '~lib/gom4z/Angle'." },
        .{ "2 / mm(1);", "Operator '/' cannot be applied to types 'i32' and '~lib/gom4z/Length'." },
    }) |t| {
        const text = try std.mem.concat(testing.allocator, u8, &.{ start, t[0] });
        defer testing.allocator.free(text);
        var made = try castle.compile(testing.allocator, text, .{});
        defer made.deinit();
        try testing.expect(made.problems.len > 0);
        const said = try std.fmt.allocPrint(testing.allocator, "{f}", .{made.problems[0]});
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(t[1], said);
    }
}

test "gom: none of it in a program that does not import it" {
    var made = try castle.compile(testing.allocator, "function $state(x: i32): i32 { return x * 2; }\n@gom class K { a: i32 = $state(4); }\nexport function go(): i32 { return new K().a; }", .{});
    defer made.deinit();
    try testing.expect(std.mem.indexOf(u8, made.wasm.?, "gom") == null);
    try testing.expectEqual(@as(usize, 0), made.gom.classes.len);
}

test "gom: set and read from outside" {
    const gpa = testing.allocator;
    var out: Out = .init(gpa);
    defer out.deinit();
    var made = try castle.compile(gpa, start ++
        \\@gom export class Plate {
        \\  width: Length = $prop(mm(60), mm(10), mm(200)); holes: i32 = $prop(4, 1);
        \\  pitch: Length = $derived(this.width / this.holes); area: Area = $derived(this.width * this.width);
        \\}
    , .{});
    defer made.deinit();
    try made.tell(&out.writer);
    const r = (try Running.start(gpa, testing.io, made.wasm.?, made.gom, &out.writer)).?;
    defer r.end();
    const g = &r.gom;
    const p = try g.create(0);
    try g.set(p, g.field(p, "width").?, "4 in");
    try testing.expectError(error.OutOfRange, g.set(p, g.field(p, "width").?, "300 mm"));
    try testing.expectError(error.DimensionMismatch, g.set(p, g.field(p, "width").?, "3 deg"));
    try testing.expectError(error.BadNumber, g.set(p, g.field(p, "holes").?, "x"));
    try g.set(p, g.field(p, "holes").?, "2");
    try g.show(p, g.field(p, "pitch").?, &out.writer);
    const runs = r.world.react.runs;
    try g.set(p, g.field(p, "holes").?, "4");
    try out.writer.writeAll(", ");
    try g.show(p, g.field(p, "pitch").?, &out.writer);
    try testing.expectEqual(runs + 1, r.world.react.runs);
    try testing.expectEqualStrings("2 in, 1 in", out.written());
}
