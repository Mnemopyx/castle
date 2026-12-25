// SPDX-License-Identifier: LGPL-3.0-or-later
// Castle's own: what `import … from "gom4z"` gives. The runes of classes
// marked `@gom`, and units of numbers. A unit is on a number's type only,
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
