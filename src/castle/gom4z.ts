// SPDX-License-Identifier: LGPL-3.0-or-later
// Castle's own: what `import … from "gom4z"` gives. The runes of classes
// marked `@reflect`, and units of numbers. A unit is on a number's type only,
// `f64<mm>`: what runs has the number and no more, and nothing converts it
// unless told to. What a unit is worth comes from gom4z's own table.

/** A parameter: state meant to be set from outside, within its limits. */
@builtin export declare function $prop<T>(value: T, min?: T, max?: T): T;
/** State: what depends on it follows when it changes. */
@builtin export declare function $state<T>(value: T): T;
/** Worked out from what it reads, when it is read and that has changed. */
@builtin export declare function $derived<T>(value: T): T;

// Units. `mm` is a type's unit in `f64<mm>`, and one millimetre in `60 * mm`.
// Your own: `@unit const hand = 4 * inch;`.

/** The unit of a number that has none: `Div<one, s>` is one of `1 / s`. */
export type one = f64;
/** The unit of a product. */
export type Mul<U, V> = f64;
/** The unit of a quotient. */
export type Div<U, V> = f64;

/** Millimetre. */
@unit export declare const mm: f64;
/** Centimetre. */
@unit export declare const cm: f64;
/** Metre. */
@unit export declare const m: f64;
/** Kilometre. */
@unit export declare const km: f64;
/** Micrometre. */
@unit export declare const um: f64;
/** Inch. */
@unit export declare const inch: f64;
/** Foot. */
@unit export declare const ft: f64;
/** Yard. */
@unit export declare const yd: f64;
/** A thousandth of an inch. */
@unit export declare const mil: f64;
/** Point, 72 to the inch. */
@unit export declare const pt: f64;
/** Degree. */
@unit export declare const deg: f64;
/** Radian. */
@unit export declare const rad: f64;
/** A whole turn. */
@unit export const turn = 360 * deg;
/** Gram. */
@unit export declare const g: f64;
/** Kilogram. */
@unit export declare const kg: f64;
/** Second. */
@unit export declare const s: f64;
/** Minute. */
@unit export declare const minute: f64;
/** Hour. */
@unit export declare const hour: f64;

/** A length in millimetres. */
export type Length = f64<mm>;
/** An area in square millimetres. */
export type Area = f64<Mul<mm, mm>>;
/** A volume in cubic millimetres. */
export type Volume = f64<Mul<Mul<mm, mm>, mm>>;
/** An angle in degrees. */
export type Angle = f64<deg>;

// What may be asked of a type while compiling, so that only one branch of an
// `if` is left. Each takes a unit, or a number that has one.

/** Whether numbers of this type have a unit. */
@builtin export declare function hasUnit<T>(): bool;
/** Whether one can be converted to the other: both lengths, both angles. */
@builtin export declare function sameKind<U, V>(): bool;
/** What one of it is worth in metres, kilograms, seconds and radians. */
@builtin export declare function scaleOf<U>(): f64;
/** How it is written after a number: "mm²". */
@builtin export declare function symbolOf<U>(): string;

/** The same in another unit: `convert<inch>(w)`. */
@inline export function convert<V, U>(x: f64<U>): f64<V> {
  if (!sameKind<U, V>()) ERROR("These units measure different things, so neither can be converted to the other.");
  // By the larger of the two over the smaller: an inch is 25.4 mm exactly.
  return (scaleOf<U>() >= scaleOf<V>() ? (x as f64) * (scaleOf<U>() / scaleOf<V>()) : (x as f64) / (scaleOf<V>() / scaleOf<U>())) as f64<V>;
}

// Operators. Both sides of the first eight have one unit; there is no
// version for two, so that is a problem and not a conversion.

@inline @operator("+") function plus<N, U>(x: N<U>, y: N<U>): N<U> { return ((x as N) + (y as N)) as N<U>; }
@inline @operator("-") function minus<N, U>(x: N<U>, y: N<U>): N<U> { return ((x as N) - (y as N)) as N<U>; }
@inline @operator("%") function rest<N, U>(x: N<U>, y: N<U>): N<U> { return ((x as N) % (y as N)) as N<U>; }
@inline @operator("==") function equals<N, U>(x: N<U>, y: N<U>): bool { return (x as N) == (y as N); }
@inline @operator("!=") function differs<N, U>(x: N<U>, y: N<U>): bool { return (x as N) != (y as N); }
@inline @operator("<") function below<N, U>(x: N<U>, y: N<U>): bool { return (x as N) < (y as N); }
@inline @operator("<=") function atMost<N, U>(x: N<U>, y: N<U>): bool { return (x as N) <= (y as N); }
@inline @operator(">") function above<N, U>(x: N<U>, y: N<U>): bool { return (x as N) > (y as N); }
@inline @operator(">=") function atLeast<N, U>(x: N<U>, y: N<U>): bool { return (x as N) >= (y as N); }

@multi @inline @operator("*") function times<N, U>(x: N<U>, y: N): N<U> { return ((x as N) * y) as N<U>; }
@multi @inline @operator("*") function times<N, U>(x: N, y: N<U>): N<U> { return (x * (y as N)) as N<U>; }
@multi @inline @operator("*") function times<N, U, V>(x: N<U>, y: N<V>): N<Mul<U, V>> { return ((x as N) * (y as N)) as N<Mul<U, V>>; }

@multi @inline @operator("/") function over<N, U>(x: N<U>, y: N): N<U> { return ((x as N) / y) as N<U>; }
@multi @inline @operator("/") function over<N, U>(x: N, y: N<U>): N<Div<one, U>> { return (x / (y as N)) as N<Div<one, U>>; }
@multi @inline @operator("/") function over<N, U>(x: N<U>, y: N<U>): N { return (x as N) / (y as N); }
@multi @inline @operator("/") function over<N, U, V>(x: N<U>, y: N<V>): N<Div<U, V>> { return ((x as N) / (y as N)) as N<Div<U, V>>; }

/** What `Math` does with numbers that have units. */
namespace UnitMath {
  @inline function inRadians<U>(x: f64<U>): f64 {
    if (!sameKind<U, rad>()) { ERROR("This takes an angle."); return 0; }
    return convert<rad>(x) as f64;
  }
  @inline export function min<N, U>(x: N<U>, y: N<U>): N<U> { return plain_min<N>(x as N, y as N) as N<U>; }
  @inline export function max<N, U>(x: N<U>, y: N<U>): N<U> { return plain_max<N>(x as N, y as N) as N<U>; }
  @inline export function abs<N, U>(x: N<U>): N<U> { return plain_abs<N>(x as N) as N<U>; }
  @inline export function floor<N, U>(x: N<U>): N<U> { return plain_floor<N>(x as N) as N<U>; }
  @inline export function ceil<N, U>(x: N<U>): N<U> { return plain_ceil<N>(x as N) as N<U>; }
  @inline export function trunc<N, U>(x: N<U>): N<U> { return plain_trunc<N>(x as N) as N<U>; }
  @inline export function round<U>(x: f64<U>): f64<U> { return Math.round(x as f64) as f64<U>; }
  @inline export function hypot<U>(x: f64<U>, y: f64<U>): f64<U> { return Math.hypot(x as f64, y as f64) as f64<U>; }
  @inline export function sqrt<U>(x: f64<Mul<U, U>>): f64<U> { return Math.sqrt(x as f64) as f64<U>; }
  @inline export function sin<U>(x: f64<U>): f64 { return Math.sin(inRadians(x)); }
  @inline export function cos<U>(x: f64<U>): f64 { return Math.cos(inRadians(x)); }
  @inline export function tan<U>(x: f64<U>): f64 { return Math.tan(inRadians(x)); }
  @inline export function atan2<U>(y: f64<U>, x: f64<U>): f64<rad> { return Math.atan2(y as f64, x as f64) as f64<rad>; }
}
// Beside the namespace, whose own names hide them in it.
@inline function plain_min<N>(x: N, y: N): N { return min<N>(x, y); }
@inline function plain_max<N>(x: N, y: N): N { return max<N>(x, y); }
@inline function plain_abs<N>(x: N): N { return abs<N>(x); }
@inline function plain_floor<N>(x: N): N { return floor<N>(x); }
@inline function plain_ceil<N>(x: N): N { return ceil<N>(x); }
@inline function plain_trunc<N>(x: N): N { return trunc<N>(x); }

// Points, directions and transforms, in the plane and in space: gom4z's
// (`transform.zig` there), as they lie in its memory, so that a host reads
// one where a program has it. A length is a number and the number of its
// unit there; a program's are in millimetres. None changes once made.
//
// `a * b` is `b` first, then `a`; `a * p` is where a point goes, `a * d`
// where a direction points then: turned and scaled, never moved.

/** gom4z's number for `mm`. */
const MM: u32 = 1;

/** [cos, sin], exact at the quarter turns. */
@inline function turnOf<U>(a: f64<U>): Direction2 {
  if (!sameKind<U, rad>()) { ERROR("This takes an angle."); return new Direction2(); }
  const q = (convert<deg>(a) as f64) / 90;
  if (q == Math.round(q)) {
    const k = q - 4 * Math.floor(q / 4);
    return k == 0 ? new Direction2(1, 0) : k == 1 ? new Direction2(0, 1) : k == 2 ? new Direction2(-1, 0) : new Direction2(0, -1);
  }
  const r = convert<rad>(a) as f64;
  return new Direction2(Math.cos(r), Math.sin(r));
}

/** A place in the plane. */
export class Point2 {
  readonly x: Length;
  private xu: u32 = MM;
  readonly y: Length;
  private yu: u32 = MM;
  private end: u32 = 0;
  constructor(x: Length = 0, y: Length = 0) { this.x = x; this.y = y; }
  toString(): string { return `(${this.x}, ${this.y}) mm`; }
}

/** A place in space. */
export class Point3 {
  readonly x: Length;
  private xu: u32 = MM;
  readonly y: Length;
  private yu: u32 = MM;
  readonly z: Length;
  private zu: u32 = MM;
  private end: u32 = 0;
  constructor(x: Length = 0, y: Length = 0, z: Length = 0) { this.x = x; this.y = y; this.z = z; }
  toString(): string { return `(${this.x}, ${this.y}, ${this.z}) mm`; }
}

/** A direction in the plane: numbers, not a place. */
export class Direction2 {
  constructor(readonly x: f64 = 0, readonly y: f64 = 0) {}
  dot(d: Direction2): f64 { return this.x * d.x + this.y * d.y; }
  get length(): f64 { return Math.sqrt(this.dot(this)); }
  /** The same way, 1 long. */
  unit(): Direction2 {
    const l = this.length;
    if (!(l > 1e-12) || !isFinite(l)) throw new Error("This direction points nowhere.");
    return new Direction2(this.x / l, this.y / l);
  }
  toString(): string { return `(${this.x}, ${this.y})`; }
}

/** A direction in space. */
export class Direction3 {
  constructor(readonly x: f64 = 0, readonly y: f64 = 0, readonly z: f64 = 0) {}
  dot(d: Direction3): f64 { return this.x * d.x + this.y * d.y + this.z * d.z; }
  /** Square to both: x × y = z. */
  cross(d: Direction3): Direction3 {
    return new Direction3(this.y * d.z - this.z * d.y, this.z * d.x - this.x * d.z, this.x * d.y - this.y * d.x);
  }
  get length(): f64 { return Math.sqrt(this.dot(this)); }
  /** The same way, 1 long. */
  unit(): Direction3 {
    const l = this.length;
    if (!(l > 1e-12) || !isFinite(l)) throw new Error("This direction points nowhere.");
    return new Direction3(this.x / l, this.y / l, this.z / l);
  }
  toString(): string { return `(${this.x}, ${this.y}, ${this.z})`; }
}

/** An affine transform of the plane: where the x axis goes, where the y axis goes, and where the origin goes, `at`. */
export class Transform2 {
  private xx: f64;
  private xy: f64;
  private yx: f64;
  private yy: f64;
  private ax: Length;
  private axu: u32 = MM;
  private ay: Length;
  private ayu: u32 = MM;
  private end: u32 = 0;
  constructor(x: Direction2 = new Direction2(1, 0), y: Direction2 = new Direction2(0, 1), at: Point2 = new Point2()) {
    this.xx = x.x; this.xy = x.y;
    this.yx = y.x; this.yy = y.y;
    this.ax = at.x; this.ay = at.y;
  }
  get x(): Direction2 { return new Direction2(this.xx, this.xy); }
  get y(): Direction2 { return new Direction2(this.yx, this.yy); }
  get at(): Point2 { return new Point2(this.ax, this.ay); }

  /** The one that leaves everything where it is. */
  static get identity(): Transform2 { return new Transform2(); }
  static translate(x: Length, y: Length): Transform2 { return new Transform2(new Direction2(1, 0), new Direction2(0, 1), new Point2(x, y)); }
  /** Counter-clockwise. */
  static rotate<U>(a: f64<U>): Transform2 {
    const t = turnOf(a);
    return new Transform2(t, new Direction2(0 - t.y, t.x));
  }
  static scale(x: f64, y: f64): Transform2 { return new Transform2(new Direction2(x, 0), new Direction2(0, y)); }
  /** x leaning by tan(x) for each unit of y, y by tan(y) for each of x. */
  static skew<U, V>(x: f64<U>, y: f64<V>): Transform2 {
    return new Transform2(new Direction2(1, UnitMath.tan(y)), new Direction2(UnitMath.tan(x), 1));
  }
  /** Standing at `at`, x along `along`. */
  static frame(at: Point2, along: Direction2): Transform2 {
    const x = along.unit();
    return new Transform2(x, new Direction2(0 - x.y, x.x), at);
  }

  /** `this * b`: `b` first, then this. */
  mul(b: Transform2): Transform2 { return new Transform2(this.turn(b.x), this.turn(b.y), this.apply(b.at)); }
  /** Where a point goes. */
  apply(p: Point2): Point2 {
    return new Point2(this.ax + this.xx * p.x + this.yx * p.y, this.ay + this.xy * p.x + this.yy * p.y);
  }
  /** Where a direction points then: not moved. */
  turn(d: Direction2): Direction2 { return new Direction2(this.xx * d.x + this.yx * d.y, this.xy * d.x + this.yy * d.y); }
  /** How much it scales areas: below 0 where it mirrors, 0 where it flattens. */
  get det(): f64 { return this.xx * this.yy - this.xy * this.yx; }
  /** Whether it has an inverse, and is finite. */
  get valid(): bool {
    const d = this.det;
    return isFinite(this.ax as f64) && isFinite(this.ay as f64) && isFinite(d) && Math.abs(d) > 1e-12 * this.x.length * this.y.length;
  }
  /** The transform that undoes it. The program stops for one that flattens: see `valid`. */
  inverse(): Transform2 {
    if (!this.valid) throw new Error("This transform flattens, so nothing undoes it.");
    const d = this.det;
    const out = new Transform2(new Direction2(this.yy / d, -this.xy / d), new Direction2(-this.yx / d, this.xx / d));
    const back = out.apply(this.at);
    out.ax = (0 - (back.x as f64)) as Length;
    out.ay = (0 - (back.y as f64)) as Length;
    return out;
  }
  /** The same about `p` instead of the origin: `p` stays put. */
  about(p: Point2): Transform2 {
    const to = Transform2.translate(p.x, p.y);
    return to.mul(this).mul(to.inverse());
  }
  /** Whether it turns and moves only, to within `tol`. */
  rigid(tol: f64 = 1e-9): bool {
    return Math.abs(this.x.length - 1) <= tol && Math.abs(this.y.length - 1) <= tol && Math.abs(this.x.dot(this.y)) <= tol && this.det > 0;
  }
  /** The same in space, z left as it is. */
  in3(): Transform3 {
    return new Transform3(new Direction3(this.xx, this.xy), new Direction3(this.yx, this.yy), new Direction3(0, 0, 1), new Point3(this.ax, this.ay));
  }
  toString(): string { return `x ${this.x}, y ${this.y}, at ${this.at}`; }
}

/** An affine transform of space; with axes 1 long and square to each other, a place to stand. */
export class Transform3 {
  private xx: f64;
  private xy: f64;
  private xz: f64;
  private yx: f64;
  private yy: f64;
  private yz: f64;
  private zx: f64;
  private zy: f64;
  private zz: f64;
  private ax: Length;
  private axu: u32 = MM;
  private ay: Length;
  private ayu: u32 = MM;
  private az: Length;
  private azu: u32 = MM;
  private end: u32 = 0;
  constructor(x: Direction3 = new Direction3(1, 0, 0), y: Direction3 = new Direction3(0, 1, 0), z: Direction3 = new Direction3(0, 0, 1), at: Point3 = new Point3()) {
    this.xx = x.x; this.xy = x.y; this.xz = x.z;
    this.yx = y.x; this.yy = y.y; this.yz = y.z;
    this.zx = z.x; this.zy = z.y; this.zz = z.z;
    this.ax = at.x; this.ay = at.y; this.az = at.z;
  }
  get x(): Direction3 { return new Direction3(this.xx, this.xy, this.xz); }
  get y(): Direction3 { return new Direction3(this.yx, this.yy, this.yz); }
  get z(): Direction3 { return new Direction3(this.zx, this.zy, this.zz); }
  get at(): Point3 { return new Point3(this.ax, this.ay, this.az); }

  /** The one that leaves everything where it is. */
  static get identity(): Transform3 { return new Transform3(); }
  static translate(x: Length, y: Length, z: Length): Transform3 {
    return new Transform3(new Direction3(1, 0, 0), new Direction3(0, 1, 0), new Direction3(0, 0, 1), new Point3(x, y, z));
  }
  /** About `axis` through the origin, right-handed. */
  static rotate<U>(axis: Direction3, a: f64<U>): Transform3 {
    const u = axis.unit(), t = turnOf(a), c = t.x, s = t.y, k = 1 - c;
    return new Transform3(
      new Direction3(c + u.x * u.x * k, u.y * u.x * k + u.z * s, u.z * u.x * k - u.y * s),
      new Direction3(u.x * u.y * k - u.z * s, c + u.y * u.y * k, u.z * u.y * k + u.x * s),
      new Direction3(u.x * u.z * k + u.y * s, u.y * u.z * k - u.x * s, c + u.z * u.z * k));
  }
  static scale(x: f64, y: f64, z: f64): Transform3 {
    return new Transform3(new Direction3(x, 0, 0), new Direction3(0, y, 0), new Direction3(0, 0, z));
  }
  /** Standing at `at` with z along `up` and x along `along`, made square to it. */
  static frame(at: Point3, along: Direction3, up: Direction3): Transform3 {
    const z = up.unit(), y = z.cross(along.unit()).unit();
    return new Transform3(y.cross(z), y, z, at);
  }

  /** `this * b`: `b` first, then this. */
  mul(b: Transform3): Transform3 { return new Transform3(this.turn(b.x), this.turn(b.y), this.turn(b.z), this.apply(b.at)); }
  /** Where a point goes. */
  apply(p: Point3): Point3 {
    return new Point3(
      this.ax + this.xx * p.x + this.yx * p.y + this.zx * p.z,
      this.ay + this.xy * p.x + this.yy * p.y + this.zy * p.z,
      this.az + this.xz * p.x + this.yz * p.y + this.zz * p.z);
  }
  /** Where a direction points then: not moved. */
  turn(d: Direction3): Direction3 {
    return new Direction3(
      this.xx * d.x + this.yx * d.y + this.zx * d.z,
      this.xy * d.x + this.yy * d.y + this.zy * d.z,
      this.xz * d.x + this.yz * d.y + this.zz * d.z);
  }
  /** How much it scales volumes: below 0 where it mirrors, 0 where it flattens. */
  get det(): f64 { return this.x.cross(this.y).dot(this.z); }
  /** Whether it has an inverse, and is finite. */
  get valid(): bool {
    const d = this.det;
    return isFinite(this.ax as f64) && isFinite(this.ay as f64) && isFinite(this.az as f64) && isFinite(d)
      && Math.abs(d) > 1e-12 * this.x.length * this.y.length * this.z.length;
  }
  /** The transform that undoes it. The program stops for one that flattens: see `valid`. */
  inverse(): Transform3 {
    if (!this.valid) throw new Error("This transform flattens, so nothing undoes it.");
    // Its rows are the cross products of the columns.
    const d = this.det, p = this.y.cross(this.z), q = this.z.cross(this.x), r = this.x.cross(this.y);
    const out = new Transform3(new Direction3(p.x / d, q.x / d, r.x / d), new Direction3(p.y / d, q.y / d, r.y / d), new Direction3(p.z / d, q.z / d, r.z / d));
    const back = out.apply(this.at);
    out.ax = (0 - (back.x as f64)) as Length;
    out.ay = (0 - (back.y as f64)) as Length;
    out.az = (0 - (back.z as f64)) as Length;
    return out;
  }
  /** The same about `p` instead of the origin: `p` stays put. */
  about(p: Point3): Transform3 {
    const to = Transform3.translate(p.x, p.y, p.z);
    return to.mul(this).mul(to.inverse());
  }
  /** Whether it turns and moves only, to within `tol`. */
  rigid(tol: f64 = 1e-9): bool {
    const x = this.x, y = this.y, z = this.z;
    return Math.abs(x.length - 1) <= tol && Math.abs(y.length - 1) <= tol && Math.abs(z.length - 1) <= tol
      && Math.abs(x.dot(y)) <= tol && Math.abs(y.dot(z)) <= tol && Math.abs(z.dot(x)) <= tol && this.det > 0;
  }
  toString(): string { return `x ${this.x}, y ${this.y}, z ${this.z}, at ${this.at}`; }
}

@multi @operator("*") function times(a: Transform2, b: Transform2): Transform2 { return a.mul(b); }
@multi @operator("*") function times(a: Transform2, p: Point2): Point2 { return a.apply(p); }
@multi @operator("*") function times(a: Transform2, d: Direction2): Direction2 { return a.turn(d); }
@multi @operator("*") function times(a: Transform3, b: Transform3): Transform3 { return a.mul(b); }
@multi @operator("*") function times(a: Transform3, p: Point3): Point3 { return a.apply(p); }
@multi @operator("*") function times(a: Transform3, d: Direction3): Direction3 { return a.turn(d); }

// Type information: what gom4z's table says of a type, a program's own
// `@reflect` classes and the host's alike. The host writes it, and programs
// read it where it is, in a memory of its own that none can write
// (`typeinfo.zig` in gom4z has its form).

@builtin declare function typeNumber<T>(): u32;
@builtin declare function typeCount(): u32;
@builtin declare function typeLoad<T>(at: u32): T;

const NONE: u32 = 0xffffffff;
/** Where the entries are, and how long each is; a field too. */
const ENTRIES: u32 = 24, ENTRY: u32 = 64, FIELD: u32 = 48;

/** The text whose place and length are at `at`. */
function typeText(at: u32): string {
  const from = typeLoad<u32>(at), n = typeLoad<u32>(at + 4);
  const bytes = new ArrayBuffer(n);
  for (let i: u32 = 0; i < n; i++) store<u8>(changetype<usize>(bytes) + i, typeLoad<u8>(from + i));
  return String.UTF8.decode(bytes);
}
function typeAt(id: u32): TypeInfo | null { return id == NONE ? null : TypeInfo.at(id); }
/** One object for each type, so that `==` says whether two are the same. */
const infos = new Map<u32, TypeInfo>();

/** What is known of a class or interface marked `@reflect`. */
export function typeInfo<T>(): TypeInfo { return TypeInfo.at(typeNumber<T>()); }

/** A type of the program's or of its host's. */
@final export class TypeInfo {
  /** `id`: its number, which it keeps as long as the host runs. */
  private constructor(readonly id: u32) {}
  /** The one with that number. */
  static at(id: u32): TypeInfo {
    if (infos.has(id)) return infos.get(id);
    if (id >= typeCount()) throw new RangeError("There is no such type.");
    const t = new TypeInfo(id);
    infos.set(id, t);
    return t;
  }
  private get entry(): u32 { return ENTRIES + this.id * ENTRY; }

  /** How many types there are: their numbers are those below it. */
  static get count(): u32 { return typeCount(); }
  /** The one whose `fullName` that is. */
  static find(fullName: string): TypeInfo | null {
    const n = typeCount(), size = <u32>String.UTF8.byteLength(fullName);
    const bytes = String.UTF8.encode(fullName);
    for (let id: u32 = 0; id < n; id++) {
      const at = ENTRIES + id * ENTRY + 8;
      // (A scope for names may be called the same.)
      if (typeLoad<u32>(at + 4) != size || typeLoad<u32>(at + 8) == 13) continue;
      const from = typeLoad<u32>(at);
      let i: u32 = 0;
      while (i < size && load<u8>(changetype<usize>(bytes) + i) == typeLoad<u8>(from + i)) i++;
      if (i == size) return TypeInfo.at(id);
    }
    return null;
  }

  get name(): string { return typeText(this.entry); }
  /** With where it is declared: "main/Plate". */
  get fullName(): string { return typeText(this.entry + 8); }
  /** "class", "interface", "float", "enum" … */
  get kind(): string {
    const k = typeLoad<u32>(this.entry + 16);
    return k < <u32>KINDS.length ? unchecked(KINDS[k]) : "";
  }
  get isAbstract(): bool { return (typeLoad<u32>(this.entry + 20) & 2) != 0; }
  /** The class it extends. */
  get parent(): TypeInfo | null { return typeAt(typeLoad<u32>(this.entry + 24)); }
  /** What a reference, an array or an optional is of. */
  get child(): TypeInfo | null { return typeAt(typeLoad<u32>(this.entry + 28)); }
  /** Whether it is `other` or extends it. */
  isA(other: TypeInfo): bool {
    for (let id = this.id; id != NONE; id = typeLoad<u32>(ENTRIES + id * ENTRY + 24)) if (id == other.id) return true;
    return false;
  }
  /** Those it declares itself, an enum's values, an interface's functions. */
  get fields(): FieldInfo[] {
    const from = typeLoad<u32>(this.entry + 40), n = typeLoad<u32>(this.entry + 44);
    const all = new Array<FieldInfo>();
    for (let i: u32 = 0; i < n; i++) all.push(new FieldInfo(from + i * FIELD));
    return all;
  }
  /** Of its own or of a class above it. */
  field(name: string): FieldInfo | null {
    for (let t: TypeInfo | null = this; t; t = t.parent) {
      const all = t.fields;
      for (let i = 0; i < all.length; i++) if (all[i].name == name) return all[i];
    }
    return null;
  }
  toString(): string { return this.name; }
}
const KINDS: StaticArray<string> = ["void", "bool", "int", "float", "enum", "struct", "union", "optional", "array", "pointer", "ref", "class", "interface", "namespace", "opaque", "fn", "function"];
const ROLES: StaticArray<string> = ["", "state", "prop", "derived"];

/** A field, or a value of an enum. */
@final export class FieldInfo {
  constructor(private at: u32) {}
  get name(): string { return typeText(this.at); }
  /** Its type; null where that has no information of its own. */
  get type(): TypeInfo | null { return typeAt(typeLoad<u32>(this.at + 8)); }
  /** From the object's start. */
  get offset(): u32 { return typeLoad<u32>(this.at + 12); }
  /** An enum's. */
  get value(): i64 { return typeLoad<i64>(this.at + 16); }
  /** Its type as it is written: "f64<mm>". */
  get typeName(): string { return typeText(this.at + 24); }
  /** Its unit's symbol, or "". */
  get unit(): string { return typeText(this.at + 32); }
  /** "state", "prop", "derived", or "". */
  get rune(): string { return ROLES[typeLoad<u32>(this.at + 40)]; }
  toString(): string { return this.name; }
}
