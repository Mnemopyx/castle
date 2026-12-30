//! Type information that programs read where Zig writes it: `shared.zig`,
//! `typeInfo` in gom4z.ts.

const std = @import("std");
const castle = @import("castle");
const gom4z = @import("gom4z");
const wasmtime = @import("wasmtime.zig");
const check = @import("check.zig");
const shared = @import("shared.zig");
const World = @import("gom_host.zig").World;
const Running = @import("run.zig").Running;
const testing = std.testing;

const start = "import { $prop, $state, $derived, mm, Length, typeInfo, TypeInfo } from \"gom4z\";\n";

test "types: what a program is told of its classes" {
    try check.says(start ++
        \\@reflect interface Shape { area(): f64; }
        \\@reflect abstract class Curve { name: string = "é"; closed: bool = true; near: Curve | null = null; }
        \\@reflect class Line extends Curve { x: f64<mm> = 1 * mm; n: i32 = 2; }
        \\@reflect export class Plate {
        \\  width: Length = $prop(60 * mm);
        \\  holes: i32 = $state(4);
        \\  half: Length = $derived(this.width / 2);
        \\  cut: Line | null = null;
        \\}
        \\const l = typeInfo<Line>(), c = typeInfo<Curve>();
        \\console.log([l.name, l.fullName, l.kind, l.parent!.name, c.isAbstract.toString(), l.isAbstract.toString()].join(" "));
        \\console.log([l.isA(c), c.isA(l), l.parent == c, l == typeInfo<Line>(), c.parent == null].join(" ") + " " + typeInfo<Shape>().kind);
        \\const tell = (t: TypeInfo): string => t.fields.map<string>(f => `${f.name}: ${f.typeName}[${f.unit}]${f.rune}@${f.offset}`).join(", ");
        \\console.log(tell(c)); console.log(tell(l)); console.log(tell(typeInfo<Plate>()));
        \\const line = new Line(); line.x = 7 * mm;
        \\console.log(load<f64>(changetype<usize>(line) + l.field("x")!.offset).toString() + " " + l.field("near")!.type!.name + " " + (l.field("no") == null).toString());
        \\console.log(TypeInfo.find("main/Plate")!.field("holes")!.type!.kind + " " + (TypeInfo.find("main/Plat") == null).toString() + " " + (TypeInfo.count > 4).toString());
    ,
        \\Line main/Line class Curve true false
        \\true false true true true interface
        \\name: ~lib/string/String[]@0, closed: bool[]@4, near: main/Curve | null[]@8
        \\x: f64<mm>[mm]@16, n: i32[]@24
        \\width: f64<mm>[mm]prop@0, holes: i32[]state@0, half: f64<mm>[mm]derived@0, cut: main/Line | null[]@0
        \\7.0 Curve true
        \\int true true
        \\
    );
    try check.wrong(start ++ "class Plain {} typeInfo<Plain>(); typeInfo<f64>();",
        \\There is no type information of 'main/Plain': only a class or interface marked '@reflect' has some.
        \\There is no type information of 'f64': only a class or interface marked '@reflect' has some.
        \\
    );
}

/// `source` run in `world`, as the file `name`.
fn run(world: *World, name: []const u8, source: []const u8, out: *std.Io.Writer) !*Running {
    var made = try castle.compile(testing.allocator, source, .{ .name = name });
    defer made.deinit();
    for (made.problems) |x| std.debug.print("{f}\n", .{x});
    return (try Running.start(testing.allocator, testing.io, made.wasm orelse return error.Refused, made.gom, .{ .world = world }, out)).?;
}

test "types: one block for several programs, by the same numbers" {
    var world: World = .{};
    world.init(testing.allocator);
    defer world.deinit();
    // One of Zig's, first.
    _ = try world.registry.valueType(testing.allocator, enum { red, green });
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const a = try run(&world, "a", start ++
        \\@reflect export class First { n: i32 = 1; }
        \\const own = typeInfo<First>();
        \\export function count(): i32 { return TypeInfo.count; }
        \\export function id(): i32 { return own.id; }
        \\export function seen(): i32 { const t = TypeInfo.find("b/Second"); return t != null && t.fields[0].name == "m" ? 1 : 0; }
        \\console.log(TypeInfo.find("b/Second") == null ? "alone" : "not alone");
    , &out.writer);
    defer a.end();
    const before = try call(a, "count");
    const mine = world.types.?.arena.entry(@intCast(try call(a, "id"))).*;
    const b = try run(&world, "b", start ++
        \\@reflect export class Second { m: f64 = 1; }
        \\const first = TypeInfo.find("a/First")!;
        \\console.log(first.name + " " + first.fields[0].name + " " + (typeInfo<Second>().id > first.id).toString());
    , &out.writer);
    defer b.end();
    try testing.expectEqualStrings("alone\nFirst n true\n", out.written());
    // The first program sees what came later, where it was all along.
    try testing.expectEqual(1, try call(a, "seen"));
    try testing.expect(try call(a, "count") > before);
    try testing.expectEqual(mine, world.types.?.arena.entry(@intCast(try call(a, "id"))).*);
}

fn call(r: *Running, name: []const u8) !i32 {
    var slots = [_]u64{0};
    const x = r.store.?;
    if (!x.call(x.function(name, null).?, &slots)) return error.Stopped;
    return @bitCast(@as(u32, @truncate(slots[0])));
}

/// (import "castle" "types" (memory 256 256)) (memory (export "memory") 1),
/// and `read`, `write` and `own`, each of an address.
const other = "\x00asm\x01\x00\x00\x00" ++
    "\x01\x06\x01\x60\x01\x7f\x01\x7f" ++
    "\x02\x14\x01\x06castle\x05types\x02\x01\x80\x02\x80\x02" ++
    "\x03\x04\x03\x00\x00\x00" ++
    "\x05\x03\x01\x00\x01" ++
    "\x07\x1f\x04\x06memory\x02\x01\x04read\x00\x00\x05write\x00\x01\x03own\x00\x02" ++
    "\x0a\x28\x03" ++
    "\x08\x00\x20\x00\x28\x42\x00\x00\x0b" ++
    "\x0c\x00\x20\x00\x41\x07\x36\x42\x00\x00\x41\x01\x0b" ++
    "\x10\x00\x20\x00\x41\x07\x36\x42\x01\x00\x20\x00\x28\x42\x01\x00\x0b";

test "types: a store is stopped, and the script goes on" {
    const gpa = testing.allocator;
    var types: shared.Types = try .init();
    defer types.deinit();
    var why: wasmtime.Why = .{};
    const m = wasmtime.Module.load(other, .types, &why) orelse {
        std.debug.print("{s}\n", .{why.told()});
        return error.NotLoaded;
    };
    defer m.deinit();
    const l: *wasmtime.Linker = try .init(gpa, .types, &.{});
    defer l.deinit();
    const x: *wasmtime.Store = try .init(gpa, l);
    defer x.deinit();
    try x.provideTypes(&types);
    try testing.expect(x.instantiate(m));
    const read = x.function("read", null).?;
    const write = x.function("write", null).?;
    const own = x.function("own", null).?;
    var slots = [_]u64{0};
    try testing.expect(x.call(read, &slots));
    try testing.expectEqual(gom4z.typeinfo.Head.magic_number, @as(u32, @truncate(slots[0])));
    const before = types.arena.head().*;
    for ([_]u32{ 0, 8, 5000, shared.size - 4 }) |at| {
        slots = .{at};
        try testing.expect(!x.call(write, &slots));
        try testing.expect(x.why().len > 0);
        slots = .{at & 0xffff};
        try testing.expect(x.call(own, &slots));
        try testing.expectEqual(7, slots[0]);
    }
    // Past it. (Wine, unlike Windows, has 0s there.)
    slots = .{shared.size};
    try testing.expect(!x.call(read, &slots) or @import("builtin").os.tag == .windows and slots[0] == 0);
    // Past its own memory is not this one.
    slots = .{70000};
    try testing.expect(!x.call(own, &slots));
    try testing.expectEqual(before, types.arena.head().*);
}

test "types: added while a script reads" {
    const gpa = testing.allocator;
    var world: World = .{};
    world.init(gpa);
    defer world.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const r = try run(&world, "a", start ++
        \\@reflect class First {}
        \\let bad = 0;
        \\export function follow(): i32 {
        \\  for (let id = typeInfo<First>().id + 1; id < 3000; id++) {
        \\    while (TypeInfo.count <= id);
        \\    const t = TypeInfo.at(id);
        \\    if (t.kind == "class" && (t.fields.length != 2 || t.fields[1].name != "last" || t.name.length == 0)) bad++;
        \\  }
        \\  return bad;
        \\}
        \\typeInfo<First>();
    , &out.writer);
    defer r.end();
    const Zig = struct {
        fn add(w: *World, failed: *bool) void {
            all(w) catch {
                failed.* = true;
            };
        }
        fn all(w: *World) !void {
            var i: u32 = 0;
            var buf: [40]u8 = undefined;
            // To the end whatever happens: the script waits for them.
            while (w.registry.count() < 3000) : (i += 1) {
                _ = try w.registry.define(gpa, &.{ .name = try std.fmt.bufPrint(&buf, "Class{d}", .{i}), .kind = .{ .class = .{ .fields = &.{
                    .{ .name = "first", .type = .{ .def = .of(f64) } },
                    .{ .name = "last", .type = .{ .def = .of(i32) } },
                } } } });
                try w.types.?.arena.sync(&w.react, &.{});
            }
        }
    };
    var failed = false;
    const t = try std.Thread.spawn(.{}, Zig.add, .{ &world, &failed });
    const bad = call(r, "follow");
    t.join();
    try testing.expect(!failed);
    try testing.expectEqual(0, try bad);
}
