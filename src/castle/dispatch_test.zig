//! Several functions of one name: `dispatch.zig`.

const says = @import("check.zig").says;
const wrong = @import("check.zig").wrong;

const shapes =
    \\class Shape { name: string = "shape"; }
    \\class Circle extends Shape {}
    \\class Rect extends Shape {}
    \\class Small extends Circle {}
    \\const c = new Circle(), r = new Rect(), k = new Small(), s: Shape = new Circle();
    \\
;

test "dispatch: by the types of all arguments, the closest" {
    try says(shapes ++
        \\@multi function hit(a: Shape, b: Shape): string { return "any"; }
        \\@multi function hit(a: Circle, b: Rect): string { return "circle rect"; }
        \\@multi function hit(a: Rect, b: Circle): string { return "rect circle"; }
        \\@multi function hit<T>(a: T, b: T): string { return "same " + nameof<T>(); }
        \\console.log([hit(c, r), hit(r, c), hit(k, r), hit(1, 2), hit(s as Shape, r as Shape)].join(", "));
        \\@multi function f(x: i32): string { return "i32"; }
        \\@multi function f(x: f64): string { return "f64"; }
        \\@multi function f(x: string): string { return "string"; }
        \\@multi function f(x: Shape | null): string { return x ? "shape" : "null"; }
        \\@multi function f<T>(x: Array<T>): string { return "array of " + nameof<T>(); }
        \\@multi function f<T>(x: T): string { return "any " + nameof<T>(); }
        \\console.log([f(1), f(1.5), f("a"), f(c), f(null), f([1, 2]), f(5000000000), f(new Map<i32, i32>())].join(", "));
        \\const g: (x: f64) => string = f;
        \\console.log(g(2));
        \\function maybe(x: Shape | null): string { return x ? named(x) : "none"; }
        \\@multi function named(x: Shape): string { return x.name; }
        \\@multi function named(x: i32): string { return "number"; }
        \\console.log(maybe(s) + maybe(null));
    ,
        \\circle rect, rect circle, circle rect, same i32, any
        \\i32, f64, string, shape, null, array of i32, f64, any Map<i32,i32>
        \\f64
        \\shapenone
        \\
    );
}

test "dispatch: operators outside classes, for two types" {
    try says(
        \\class V { constructor(public x: f64) {} }
        \\class W extends V { @operator("+") plus(o: W): W { return new W(this.x + o.x + 100); } }
        \\@multi @operator("*") function mul(a: V, b: f64): V { return new V(a.x * b); }
        \\@multi @operator("*") function mul(a: f64, b: V): V { return new V(a * b.x); }
        \\@multi @operator("*") function mul(a: V, b: V): f64 { return a.x * b.x; }
        \\@operator("+") function add(a: V, b: V): V { return new V(a.x + b.x); }
        \\@operator.prefix("-") function neg(a: V): V { return new V(-a.x); }
        \\const v = new V(3), w = new W(4);
        \\console.log([(v * 2).x, (2 * v).x, v * v, (-v).x, (v + w).x, (w + w).x, (v + v + v * 2).x].join(" "));
        \\let q = v; q *= 3; q += v;
        \\console.log(q.x.toString() + " " + v.x.toString() + " " + (1 + 2 * 3).toString() + " " + (v == q).toString());
    ,
        \\6.0 6.0 9.0 -3.0 7.0 108.0 12.0
        \\12.0 3.0 7 false
        \\
    );
}

test "dispatch: methods, each version overridden by itself" {
    try says(shapes ++
        \\class A { @multi m(x: i32): string { return "A i32"; } @multi m(x: string): string { return "A string"; } }
        \\class B extends A { @multi m(x: i32): string { return "B i32"; } @multi m(x: Shape): string { return "B shape"; } }
        \\class C extends B { @multi m(x: string): string { return "C string"; } }
        \\const a: A = new B(), b = new B(), d: A = new C();
        \\console.log([a.m(1), a.m("x"), b.m(1), b.m("s"), b.m(c), d.m(1), d.m("x"), new C().m(r)].join(", "));
        \\class S { @multi static of(x: i32): string { return "i32"; } @multi static of(x: f64): string { return "f64"; } }
        \\console.log(S.of(1) + " " + S.of(0.5));
        \\namespace N { @multi export function size(x: i32): i32 { return x; } @multi export function size(x: string): i32 { return x.length; } }
        \\console.log((N.size(5) + N.size("abc")).toString());
    ,
        \\B i32, A string, B i32, A string, B shape, B i32, C string, B shape
        \\i32 f64
        \\8
        \\
    );
}

test "dispatch: what is wrong with a call" {
    try wrong(shapes ++
        \\@multi function hit(a: Shape, b: Shape): string { return "any"; }
        \\@multi function hit(a: Circle, b: Shape): string { return "circle"; }
        \\@multi function hit(a: Shape, b: Circle): string { return "circle"; }
        \\hit(s, r);
        \\hit(c, c);
        \\hit(1, c);
        \\hit(c);
        \\hit(nothing, c);
    ,
        \\'hit' is picked by the declared types, but this object may be of a class that a closer version is for: (Circle, Shape). Say which is meant with 'as'.
        \\Versions of 'hit' suit (main/Circle, main/Circle) equally well: (Circle, Shape) and (Shape, Circle).
        \\No version of 'hit' takes (i32, main/Circle). There is (Shape, Shape), (Circle, Shape) and (Shape, Circle).
        \\No version of 'hit' takes (main/Circle). There is (Shape, Shape), (Circle, Shape) and (Shape, Circle).
        \\Cannot find name 'nothing'.
        \\
    );
    try wrong("@operator(\"+\") function plus(a: f64, b: f64): f64 { return a; }", "Decorator '@operator' is not valid here.\n");
    try wrong("@multi @operator(\"+\") function plus(a: f64, b: f64): f64 { return a; }", "An operator takes at least one class, or one number with a unit: 'plus'.\n");
    try wrong("@multi function f(a: i32): void {}\n@multi function f(b: i32): void {}\nf(1);", "Duplicate function implementation.\nVersions of 'f' suit (i32) equally well: (i32) and (i32).\n");
    // As with asc, where they are not marked.
    try wrong("function f(a: i32): void {}\nfunction f(a: string): void {}", "Duplicate identifier 'f'.\n");
    try wrong("@multi function f(a: i32): void {}\nfunction f(a: string): void {}", "Duplicate identifier 'f'.\n");
}
