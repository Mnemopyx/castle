//! Classes marked `@reflect`, run: `gom.zig` and `gom_host.zig`.

const std = @import("std");
const castle = @import("castle");
const check = @import("check.zig");
const Running = @import("run.zig").Running;
const testing = std.testing;
const Out = std.Io.Writer.Allocating;

const start = "import { $prop, $state, $derived, one, Mul, Div, Length, Area, Volume, Angle, mm, cm, m, inch, deg, rad, s, hour, kg, convert, hasUnit, sameKind, scaleOf, symbolOf } from \"gom4z\";\n";

fn says(comptime source: []const u8, expected: []const u8) !void {
    return check.says(start ++ source, expected);
}
fn wrong(comptime source: []const u8, expected: []const u8) !void {
    return check.wrong(start ++ source, expected);
}

test "units: numbers with them" {
    try says(
        \\const w = 60 * mm, h: Length = mm(40), a: Area = w * h, v: f64<Div<mm, s>> = w / (2 * s);
        \\console.log([w + h, w - h, -w, w % (7 * mm), w * 2, 2 * w, w / 4].join(" "));
        \\console.log((a / w).toString() + " " + (h / (w * w / h)).toString() + " " + (w / h).toString() + " " + (1 / v).toString());
        \\console.log([w > h, w <= h, w == h, w != h, w > 0, 0 < w].join(" "));
        \\let x = w; x += h; x *= 2; x /= 4; x -= 1 * mm;
        \\console.log(x.toString() + " " + (w as f64).toString() + ` ${w}`);
        \\console.log([convert<mm>(1 * inch), convert<mm>(a / (30 * mm))].join(" ") + " " + convert<inch>(127 * mm).toString() + " " + convert<rad>(180 * deg).toString());
        \\console.log(Math.min(w, h).toString() + " " + Math.sin(90 * deg).toString() + " " + Math.sqrt(w * w).toString() + " " + Math.hypot(30 * mm, h).toString());
        \\const small = 1.5 as f32<mm>, whole = 7 as i32<mm>;
        \\console.log((small * 2).toString() + " " + (whole / 2).toString() + " " + sizeof<f32<mm>>().toString());
        \\console.log(symbolOf<Div<Mul<kg, m>, Mul<s, s>>>() + " " + scaleOf<Area>().toString() + " " + hasUnit<f64>().toString());
        \\const all: Length[] = [w, h, 0]; all.push(5 * mm);
        \\console.log(all.reduce((x, y) => x + y, 0 * mm).toString() + " " + all.join(" "));
    ,
        \\100.0 20.0 -60.0 4.0 120.0 120.0 15.0
        \\40.0 0.4444444444444444 1.5 0.03333333333333333
        \\true false false true true true
        \\49.0 60.0 60.0
        \\25.4 80.0 5.0 3.141592653589793
        \\40.0 1.0 60.0 50.0
        \\3.0 3 4
        \\kg·m/s² 0.000001 false
        \\105.0 60.0 40.0 0.0 5.0
        \\
    );
}

test "units: your own, and functions for any" {
    try says(
        \\@unit const hand = 4 * inch;
        \\@unit export const knot = 1852 * m / hour;
        \\console.log(convert<mm>(2 * hand).toString() + " " + convert<Div<m, s>>(36 * knot).toString() + " " + symbolOf<Div<hand, s>>());
        \\function twice<U>(x: f64<U>): f64<U> { return x + x; }
        \\class Box<U> { constructor(public w: f64<U>) {} get area(): f64<Mul<U, U>> { return this.w * this.w; } }
        \\console.log(twice(3 * hand).toString() + " " + new Box(5 * cm).area.toString());
        \\@multi function kind(x: f64): string { return "number"; }
        \\@multi function kind(x: f64<mm>): string { return "mm"; }
        \\@multi function kind<U>(x: f64<U>): string {
        \\  if (sameKind<U, mm>()) return kind(convert<mm>(x));
        \\  else if (sameKind<U, deg>()) return "angle";
        \\  return "unit " + symbolOf<U>();
        \\}
        \\@multi function kind<T>(x: T): string { return hasUnit<T>() ? "unit" : "any"; }
        \\console.log([kind(1), kind(w()), kind(2 * inch), kind(3 * rad), kind(4 * kg), kind("x"), kind(1 as i32<mm>)].join(", "));
        \\function w(): Length { return 1 * mm; }
    ,
        \\203.2 18.52 hand/s
        \\6.0 25.0
        \\number, mm, mm, angle, unit kg, any, mm
        \\
    );
}

test "units: what is wrong" {
    try wrong(
        \\const w = 60 * mm;
        \\w + 5;
        \\w + 1 * inch;
        \\let a: f64 = w;
        \\a = w;
        \\const b: Length = 5;
        \\const c: Length = 3 * inch;
        \\w as f64<inch>;
        \\let d = w; d++;
        \\w ** 2;
        \\Math.sin(w);
        \\convert<kg>(w);
        \\let e: mm = 5;
        \\let f: f64<Length>;
        \\new Array<mm>();
        \\sqrt(w);
        \\function area(w: Length, h: Length): Area { return w * h; }
        \\area(3, 4 * mm);
        \\@unit const bad = -3 * mm;
        \\let x: f64<bad>;
    ,
        \\No version of '+' takes (f64<mm>, i32). There is (N<U>, N<U>).
        \\No version of '+' takes (f64<mm>, f64<inch>). There is (N<U>, N<U>).
        \\Conversion from type 'f64<mm>' to 'f64' requires an explicit cast.
        \\Conversion from type 'f64<mm>' to 'f64' requires an explicit cast.
        \\Conversion from type 'f64' to 'f64<mm>' requires an explicit cast.
        \\Type 'f64<inch>' is not assignable to type 'f64<mm>'.
        \\Type 'f64<mm>' is not assignable to type 'f64<inch>'.
        \\No version of '++' takes (f64<mm>). There is none.
        \\No version of '**' takes (f64<mm>, i32). There is none.
        \\User-defined: "This takes an angle."
        \\User-defined: "These units measure different things, so neither can be converted to the other."
        \\Type 'mm' is illegal in this context.
        \\'f64<mm>' is not a unit.
        \\Type 'mm' is illegal in this context.
        \\Operation 'sqrt' cannot be applied to type 'f64<mm>'.
        \\Conversion from type 'f64' to 'f64<mm>' requires an explicit cast.
        \\What a unit is worth is a number above 0, or that times or by other units, known while compiling.
        \\
    );
}

test "gom: derived values follow state, and are worked out only then" {
    try says(
        \\let runs = 0;
        \\function counted(x: i32): i32 { runs++; return x; }
        \\@reflect class A {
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
        \\@reflect class Point { x: f64 = $state(1); constructor(x: f64) { this.x = x; } name: string = $state("p"); }
        \\@reflect class Line { a: Point = $state(new Point(1)); b: Point | null = $state(null);
        \\  span: f64 = $derived(this.b ? this.b!.x - this.a.x : -1);
        \\  far: Point = $derived(this.b && this.b!.x > this.a.x ? this.b! : this.a); }
        \\@reflect class Named extends Line { label: string = $state("one"); note: string | null = null;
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

test "gom: the tag alone leaves fields where they are" {
    const gpa = testing.allocator;
    var out: Out = .init(gpa);
    defer out.deinit();
    var made = try castle.compile(gpa, start ++
        \\@reflect class Dot { x: i32 = 3; y: f64 = 4; far(): f64 { return this.x + this.y; } }
        \\@reflect export class Loud extends Dot { times: i32 = $prop(2); both: f64 = $derived(this.times * this.far()); }
        \\@reflect export class Still extends Loud { z: i32 = 1; }
        \\const d = new Dot(), l = new Loud();
        \\l.x = 6;
        \\console.log(`${offsetof<Dot>()} ${d.far()} ${l.both} ${new Still().z}`);
    , .{});
    defer made.deinit();
    try made.tell(&out.writer);
    try testing.expectEqual(@as(usize, 3), made.gom.classes.len);
    // Its name, for those below it, and none of its fields.
    try testing.expectEqualStrings("Dot", made.gom.classes[0].name);
    try testing.expectEqual(@as(usize, 0), made.gom.classes[0].fields.len);
    const r = (try Running.start(gpa, testing.io, made.wasm.?, made.gom, .{}, &out.writer)).?;
    defer r.end();
    const p = try r.gom.create(2);
    try r.gom.set(p, r.gom.field(p, "times").?, "5");
    try r.gom.show(p, r.gom.field(p, "both").?, &out.writer);
    try testing.expectEqualStrings("16 7.0 20.0 1\n35", out.written());
}

test "gom: what stops a program" {
    const A = "@reflect class A { w: Length = $prop(mm(5), mm(1), mm(9)); n: i32 = $state(0); bad: i32 = $derived(broken(this)); loop: i32 = $derived(this.loop2); loop2: i32 = $derived(this.loop); zero: i32 = $derived(1 / this.n); }\nfunction broken(a: A): i32 { a.n = 5; return 1; }\nconst a = new A();";
    try says(A ++ "a.w = 10 * mm;", "Stopped: w: 10 mm is not in 1 mm to 9 mm\n");
    try says(A ++ "a.bad;", "Stopped: a $derived (bad) cannot write state: n\n");
    try says(A ++ "a.loop;", "Stopped: loop depends on itself\n");
    try says(A ++ "a.zero;", "Stopped: integer divide by zero\n");
    try says("@reflect class A { w: i32 = $prop(5, 6); }\nnew A();", "Stopped: w: 5 is not in 6 or more\n");
}

test "gom: what is not compiled" {
    try wrong("class A { n: i32 = $state(1); }\nnew A();", "'$state' gives a field of a class marked '@reflect' its value; it means nothing elsewhere.\n");
    try wrong("let n = $derived(1);", "'$derived' gives a field of a class marked '@reflect' its value; it means nothing elsewhere.\n");
    try wrong("class A {}\n@reflect class B extends A {}\nnew B();", "'B' is marked '@reflect' and 'A' is not: one can only extend the other if both are.\n");
    try wrong("@reflect class A { n: i32 = $state(1); m: i32 = $derived(this.n = 2); }\nnew A();", "What a '$derived' is worked out by cannot write state: 'n'.\n");
    try wrong("@reflect class A { n: i32 = $derived(1); }\nnew A().n = 2;", "Cannot assign to 'main/A#n' because it is a constant or a read-only property.\n");
    try wrong("@reflect class A { w: Length = $prop(5); }\nnew A();", "Conversion from type 'f64' to 'f64<mm>' requires an explicit cast.\n");
    try wrong("@reflect class A { w: Length = $prop(5 * mm); a: Area = $derived(this.w); }\nnew A();", "Type 'f64<mm>' is not assignable to type 'f64<Mul<mm, mm>>'.\n");
}

test "gom: none of it in a program that does not import it" {
    var made = try castle.compile(testing.allocator, "function $state(x: i32): i32 { return x * 2; }\n@reflect class K { a: i32 = $state(4); }\nexport function go(): i32 { return new K().a; }", .{});
    defer made.deinit();
    try testing.expect(std.mem.indexOf(u8, made.wasm.?, "gom") == null);
    try testing.expectEqual(@as(usize, 0), made.gom.classes.len);
}

test "gom: set and read from outside" {
    const gpa = testing.allocator;
    var out: Out = .init(gpa);
    defer out.deinit();
    var made = try castle.compile(gpa, start ++
        \\@unit const hand = 4 * inch;
        \\@reflect export class Plate {
        \\  width: Length = $prop(mm(60), mm(10), mm(200)); holes: i32 = $prop(4, 1);
        \\  pitch: Length = $derived(this.width / this.holes); area: Area = $derived(this.width * this.width);
        \\  tall: f64<hand> = $prop(3 * hand); speed: f64<Div<mm, s>> = $derived(this.width / (2 * s));
        \\}
    , .{});
    defer made.deinit();
    try made.tell(&out.writer);
    const r = (try Running.start(gpa, testing.io, made.wasm.?, made.gom, .{}, &out.writer)).?;
    defer r.end();
    const g = &r.gom;
    const p = try g.create(0);
    try g.set(p, g.field(p, "width").?, "4 in");
    try testing.expectError(error.OutOfRange, g.set(p, g.field(p, "width").?, "300 mm"));
    try testing.expectError(error.DimensionMismatch, g.set(p, g.field(p, "width").?, "3 deg"));
    try testing.expectError(error.BadNumber, g.set(p, g.field(p, "holes").?, "x"));
    try g.set(p, g.field(p, "holes").?, "2");
    try g.show(p, g.field(p, "pitch").?, &out.writer);
    const runs = r.world.cx.counts.runs;
    try g.set(p, g.field(p, "holes").?, "4");
    try out.writer.writeAll(", ");
    try g.show(p, g.field(p, "pitch").?, &out.writer);
    try testing.expectEqual(runs + 1, r.world.cx.counts.runs);
    // As it was given, and as it is read.
    try out.writer.writeAll("; ");
    try g.show(p, g.field(p, "width").?, &out.writer);
    try out.writer.writeAll(", ");
    try g.show(p, g.field(p, "speed").?, &out.writer);
    try g.set(p, g.field(p, "tall").?, "2");
    try out.writer.writeAll("; ");
    try g.show(p, g.field(p, "tall").?, &out.writer);
    try testing.expectEqualStrings("50.8 mm, 25.4 mm; 4 in, 50.8 mm/s; 2 hand", out.written());
}

test "gom: goes on after a value that could not be worked out" {
    const gpa = testing.allocator;
    var out: Out = .init(gpa);
    defer out.deinit();
    var made = try castle.compile(gpa, start ++
        \\class Box { constructor(public side: i32) {} }
        \\function cut(n: i32): Box { const b = new Box(n); if (n > 5) throw new Error("too big: " + n.toString()); return b; }
        \\@reflect export class Part { n: i32 = $prop(4); times: i32 = $prop(2); box: Box = $derived(cut(this.n)); twice: i32 = $derived(this.times * this.box.side); }
    , .{});
    defer made.deinit();
    try made.tell(&out.writer);
    const r = (try Running.start(gpa, testing.io, made.wasm.?, made.gom, .{}, &out.writer)).?;
    defer r.end();
    const g = &r.gom;
    const p = try g.create(0);
    try testing.expectEqualStrings("main/Box", g.field(p, "box").?.holds.object);
    try g.show(p, g.field(p, "twice").?, &out.writer);
    try out.writer.writeAll("\n");
    // Often, to see that it leaves nothing on the stack.
    for (0..2000) |_| {
        try g.set(p, g.field(p, "n").?, "7");
        try testing.expectError(error.Stopped, g.show(p, g.field(p, "twice").?, &out.writer));
        r.call.aborted = true;
        try r.stopped();
        // The last there was.
        try testing.expectEqual(@as(i32, 8), std.mem.bytesToValue(i32, r.world.cx.last(p, "twice").?.bytes));
        try g.set(p, g.field(p, "n").?, "4");
        try g.show(p, g.field(p, "twice").?, &out.writer);
        out.shrinkRetainingCapacity(2);
    }
    try testing.expectEqualStrings("8\n", out.written());
}

const shapes = "import { $prop, $derived, mm, cm, inch, deg, rad, Length, convert, Point2, Point3, Direction2, Direction3, Transform2, Transform3 } from \"gom4z\";\n";

test "transforms: the right one first, points moved, directions not" {
    try check.says(shapes ++
        \\const place = Transform2.translate(60 * mm, 0) * Transform2.rotate(90 * deg);
        \\console.log(`${place * new Point2(10 * mm, 0)} ${place * new Direction2(1, 0)} ${place}`);
        \\console.log(`${Transform2.rotate(90 * deg) * Transform2.translate(60 * mm, 0) * new Point2(10 * mm, 0)}`);
        \\const p = new Point2(5 * mm, convert<mm>(1 * inch)), t = Transform2.rotate(0.3 * rad).about(p) * Transform2.scale(2, -0.5) * Transform2.skew(20 * deg, 0 * deg);
        \\const back = t.inverse() * (t * p);
        \\console.log((Math.abs(back.x - p.x) < 1e-9 * mm && Math.abs(back.y - p.y) < 1e-9 * mm).toString() + ` ${Math.round(t.det * 1000)} ${t.rigid()} ${place.rigid()} ${Transform2.scale(1, 0).valid}`);
        \\const x = Transform3.rotate(new Direction3(2, 0, 0), 90 * deg), z = Transform3.rotate(new Direction3(0, 0, 1), 90 * deg);
        \\console.log(`${z * x * new Direction3(0, 1, 0)} ${x * z * z * new Direction3(1)} ${(z * x).inverse() * (z * x) * new Point3(1 * mm, 2 * mm, 3 * mm)}`);
        \\console.log(`${Transform3.frame(new Point3(0, 0, 8 * mm), new Direction3(1, 0, 1), new Direction3(0, 0, 5))}`);
        \\console.log(`${offsetof<Point2>()} ${offsetof<Point3>()} ${offsetof<Direction2>()} ${offsetof<Direction3>()} ${offsetof<Transform2>()} ${offsetof<Transform3>()}`);
        \\console.log(`${place.in3() * new Point3(10 * mm, 0, 4 * mm)}`);
    ,
        \\(60.0, 10.0) mm (0.0, 1.0) x (0.0, 1.0), y (-1.0, 0.0), at (60.0, 0.0) mm
        \\(0.0, 70.0) mm
        \\true -1000.0 false true false
        \\(0.0, 0.0, 1.0) (-1.0, 0.0, 0.0) (1.0, 2.0, 3.0) mm
        \\x (1.0, 0.0, 0.0), y (0.0, 1.0, 0.0), z (0.0, 0.0, 1.0), at (0.0, 0.0, 8.0) mm
        \\32 48 16 24 64 120
        \\(60.0, 10.0, 4.0) mm
        \\
    );
}

test "transforms: what is wrong" {
    try check.wrong(shapes ++
        \\const t = Transform2.rotate(30 * deg);
        \\t * new Point3();
        \\new Point2() * t;
        \\Transform2.translate(2 * inch, 0);
        \\Transform2.rotate(30 * mm);
        \\t.at.x = 5 * mm;
        \\@reflect export class Tile { at: Point2 = $prop(new Point2(), new Point2()); }
    ,
        \\Operator '*' cannot be applied to types '~lib/gom4z/Transform2' and '~lib/gom4z/Point3'.
        \\Operator '*' cannot be applied to types '~lib/gom4z/Point2' and '~lib/gom4z/Transform2'.
        \\Type 'f64<inch>' is not assignable to type 'f64<mm>'.
        \\User-defined: "This takes an angle."
        \\Cannot assign to '~lib/gom4z/Point2#x' because it is a constant or a read-only property.
        \\Expected 1 arguments, but got 2.
        \\
    );
}

test "transforms: as fields, gom4z's own values" {
    const gom4z = @import("gom4z");
    const units = gom4z.units;
    const gpa = testing.allocator;
    var made = try castle.compile(gpa, shapes ++
        \\@reflect export class Tile {
        \\  place: Transform2 = $prop(Transform2.translate(60 * mm, 5 * mm) * Transform2.rotate(90 * deg));
        \\  stand: Transform3 = $prop(new Transform3());
        \\  corner: Point2 = $derived(this.place * new Point2(10 * mm, 0));
        \\  up: Direction3 = $derived(this.stand * new Direction3(0, 0, 1));
        \\}
    , .{});
    defer made.deinit();
    try testing.expect(made.wasm != null);
    var out: Out = .init(gpa);
    defer out.deinit();
    const r = (try Running.start(gpa, testing.io, made.wasm.?, made.gom, .{}, &out.writer)).?;
    defer r.end();
    const g = &r.gom;
    const tile = try g.create(0);
    const Show = struct {
        fn is(o: *Out, h: anytype, obj: anytype, name: []const u8, want: []const u8) !void {
            o.clearRetainingCapacity();
            try h.show(obj, h.field(obj, name).?, &o.writer);
            try testing.expectEqualStrings(want, o.written());
        }
    };
    // What the program wrote is a Transform2 where gom4z has it.
    const place = std.mem.bytesToValue(gom4z.Transform2, (try g.cx.read(tile, "place")).bytes);
    try testing.expect(place.eql(gom4z.Transform2.translate(.of(60, units.mm), .of(5, units.mm)).mul(.rotate(.of(90, units.deg))), 0));
    try Show.is(&out, g, tile, "corner", "(60 mm, 15 mm)");
    // And what the host writes, the program reads, in its own unit.
    g.cx.txns.begin();
    defer g.cx.txns.end();
    const moved: gom4z.Transform2 = .translate(.of(1, units.inch), .of(0, units.mm));
    try g.cx.write(tile, "place", g.field(tile, "place").?.type, std.mem.asBytes(&moved));
    try Show.is(&out, g, tile, "place", "x (1, 0), y (0, 1), at (1 in, 0 mm)");
    try Show.is(&out, g, tile, "corner", "(35.4 mm, 0 mm)");
    const stand = gom4z.Transform3.frame(.of(.{ 1, 2, 3 }, units.cm), .{ .y = 1 }, .{ .x = 1 }).?;
    try g.cx.write(tile, "stand", g.field(tile, "stand").?.type, std.mem.asBytes(&stand));
    try Show.is(&out, g, tile, "up", "(1, 0, 0)");
}
