// SPDX-License-Identifier: LGPL-3.0-or-later
// Castle's own: what `import … from "gom4z"` gives. The runes of classes
// marked `@gom`, and numbers with units. What needs the host's gom4z is
// asked of it (its module "gom").

/** A parameter: state meant to be set from outside, within its limits. */
// @ts-ignore: decorator
@builtin export declare function $prop<T>(value: T, min?: T, max?: T): T;
/** State: what depends on it follows when it changes. */
// @ts-ignore: decorator
@builtin export declare function $state<T>(value: T): T;
/** Worked out from what it reads, when it is read and that has changed. */
// @ts-ignore: decorator
@builtin export declare function $derived<T>(value: T): T;

/** gom4z's number for a unit. */
type Unit = u32;

// @ts-ignore: decorator
@external("gom", "convert") declare function convert(value: f64, from: Unit, to: Unit): f64;
// @ts-ignore: decorator
@external("gom", "multiply") declare function multiply(a: f64, x: Unit, b: f64, y: Unit): f64;
// @ts-ignore: decorator
@external("gom", "divide") declare function divide(a: f64, x: Unit, b: f64, y: Unit): f64;
// @ts-ignore: decorator
@external("gom", "unit") declare function lastUnit(): Unit;

/** A number and its unit. It never changes; another is made. */
export abstract class Quantity {
  constructor(readonly value: f64, readonly unit: Unit) {}
  /** Its number in the unit of `other`. */
  protected like(other: Quantity): f64 {
    return this.unit == other.unit ? this.value : convert(this.value, this.unit, other.unit);
  }
  toString(): string {
    let text = this.value.toString();
    if (text.endsWith(".0")) text = text.substring(0, text.length - 2);
    const unit = symbol(this.unit);
    return unit == "\u00b0" ? text + unit : text + " " + unit;
  }
}

// @ts-ignore: decorator
@external("gom", "symbol") declare function letter(unit: Unit, index: i32): i32;
function symbol(unit: Unit): string {
  let text = "";
  for (let i = 0, x = 0; x = letter(unit, i); i++) text += String.fromCharCode(x);
  return text;
}

// `*` and `/` where a quantity is on either side: the compiler picks one.

function times<T extends Quantity>(k: f64, x: T): T { return instantiate<T>(k * x.value, x.unit); }
function scaled<T extends Quantity>(x: T, k: f64): T { return instantiate<T>(x.value * k, x.unit); }
function divided<T extends Quantity>(x: T, k: f64): T { return instantiate<T>(x.value / k, x.unit); }
function ratio<T extends Quantity>(x: T, y: T): f64 {
  return x.value / (x.unit == y.unit ? y.value : convert(y.value, y.unit, x.unit));
}
function product<T extends Quantity>(x: Quantity, y: Quantity): T {
  const value = multiply(x.value, x.unit, y.value, y.unit);
  return instantiate<T>(value, lastUnit());
}
function quotient<T extends Quantity>(x: Quantity, y: Quantity): T {
  const value = divide(x.value, x.unit, y.value, y.unit);
  return instantiate<T>(value, lastUnit());
}

export class Length extends Quantity {
  /** Its number in a unit, as in `x.in(mm)`. */
  in(unit: (value: f64) => Length): f64 { return this.like(unit(1)); }
  // @ts-ignore: decorator
  @operator("+") private plus(other: Length): Length { return new Length(this.value + other.like(this), this.unit); }
  // @ts-ignore: decorator
  @operator("-") private minus(other: Length): Length { return new Length(this.value - other.like(this), this.unit); }
  // @ts-ignore: decorator
  @operator.prefix("-") private negated(): Length { return new Length(-this.value, this.unit); }
  // @ts-ignore: decorator
  @operator("==") private static equals(a: Length | null, b: Length | null): bool {
    if (!changetype<usize>(a) || !changetype<usize>(b)) return changetype<usize>(a) == changetype<usize>(b);
    return a!.value == b!.like(a!);
  }
  // @ts-ignore: decorator
  @operator("!=") private static differs(a: Length | null, b: Length | null): bool {
    if (!changetype<usize>(a) || !changetype<usize>(b)) return changetype<usize>(a) != changetype<usize>(b);
    return a!.value != b!.like(a!);
  }
  // @ts-ignore: decorator
  @operator("<") private below(other: Length): bool { return this.value < other.like(this); }
  // @ts-ignore: decorator
  @operator("<=") private atMost(other: Length): bool { return this.value <= other.like(this); }
  // @ts-ignore: decorator
  @operator(">") private above(other: Length): bool { return this.value > other.like(this); }
  // @ts-ignore: decorator
  @operator(">=") private atLeast(other: Length): bool { return this.value >= other.like(this); }
}

export class Area extends Quantity {
  /** Its number in a unit of length's square, as in `x.in(mm)`. */
  in(unit: (value: f64) => Length): f64 { const a = unit(1); return this.like(a * a); }
  // @ts-ignore: decorator
  @operator("+") private plus(other: Area): Area { return new Area(this.value + other.like(this), this.unit); }
  // @ts-ignore: decorator
  @operator("-") private minus(other: Area): Area { return new Area(this.value - other.like(this), this.unit); }
  // @ts-ignore: decorator
  @operator.prefix("-") private negated(): Area { return new Area(-this.value, this.unit); }
  // @ts-ignore: decorator
  @operator("==") private static equals(a: Area | null, b: Area | null): bool {
    if (!changetype<usize>(a) || !changetype<usize>(b)) return changetype<usize>(a) == changetype<usize>(b);
    return a!.value == b!.like(a!);
  }
  // @ts-ignore: decorator
  @operator("!=") private static differs(a: Area | null, b: Area | null): bool {
    if (!changetype<usize>(a) || !changetype<usize>(b)) return changetype<usize>(a) != changetype<usize>(b);
    return a!.value != b!.like(a!);
  }
  // @ts-ignore: decorator
  @operator("<") private below(other: Area): bool { return this.value < other.like(this); }
  // @ts-ignore: decorator
  @operator("<=") private atMost(other: Area): bool { return this.value <= other.like(this); }
  // @ts-ignore: decorator
  @operator(">") private above(other: Area): bool { return this.value > other.like(this); }
  // @ts-ignore: decorator
  @operator(">=") private atLeast(other: Area): bool { return this.value >= other.like(this); }
}

export class Volume extends Quantity {
  /** Its number in a unit of length's cube, as in `x.in(mm)`. */
  in(unit: (value: f64) => Length): f64 { const a = unit(1); return this.like(a * a * a); }
  // @ts-ignore: decorator
  @operator("+") private plus(other: Volume): Volume { return new Volume(this.value + other.like(this), this.unit); }
  // @ts-ignore: decorator
  @operator("-") private minus(other: Volume): Volume { return new Volume(this.value - other.like(this), this.unit); }
  // @ts-ignore: decorator
  @operator.prefix("-") private negated(): Volume { return new Volume(-this.value, this.unit); }
  // @ts-ignore: decorator
  @operator("==") private static equals(a: Volume | null, b: Volume | null): bool {
    if (!changetype<usize>(a) || !changetype<usize>(b)) return changetype<usize>(a) == changetype<usize>(b);
    return a!.value == b!.like(a!);
  }
  // @ts-ignore: decorator
  @operator("!=") private static differs(a: Volume | null, b: Volume | null): bool {
    if (!changetype<usize>(a) || !changetype<usize>(b)) return changetype<usize>(a) != changetype<usize>(b);
    return a!.value != b!.like(a!);
  }
  // @ts-ignore: decorator
  @operator("<") private below(other: Volume): bool { return this.value < other.like(this); }
  // @ts-ignore: decorator
  @operator("<=") private atMost(other: Volume): bool { return this.value <= other.like(this); }
  // @ts-ignore: decorator
  @operator(">") private above(other: Volume): bool { return this.value > other.like(this); }
  // @ts-ignore: decorator
  @operator(">=") private atLeast(other: Volume): bool { return this.value >= other.like(this); }
}

export class Angle extends Quantity {
  /** Its number in a unit, as in `x.in(deg)`. */
  in(unit: (value: f64) => Angle): f64 { return this.like(unit(1)); }
  // @ts-ignore: decorator
  @operator("+") private plus(other: Angle): Angle { return new Angle(this.value + other.like(this), this.unit); }
  // @ts-ignore: decorator
  @operator("-") private minus(other: Angle): Angle { return new Angle(this.value - other.like(this), this.unit); }
  // @ts-ignore: decorator
  @operator.prefix("-") private negated(): Angle { return new Angle(-this.value, this.unit); }
  // @ts-ignore: decorator
  @operator("==") private static equals(a: Angle | null, b: Angle | null): bool {
    if (!changetype<usize>(a) || !changetype<usize>(b)) return changetype<usize>(a) == changetype<usize>(b);
    return a!.value == b!.like(a!);
  }
  // @ts-ignore: decorator
  @operator("!=") private static differs(a: Angle | null, b: Angle | null): bool {
    if (!changetype<usize>(a) || !changetype<usize>(b)) return changetype<usize>(a) != changetype<usize>(b);
    return a!.value != b!.like(a!);
  }
  // @ts-ignore: decorator
  @operator("<") private below(other: Angle): bool { return this.value < other.like(this); }
  // @ts-ignore: decorator
  @operator("<=") private atMost(other: Angle): bool { return this.value <= other.like(this); }
  // @ts-ignore: decorator
  @operator(">") private above(other: Angle): bool { return this.value > other.like(this); }
  // @ts-ignore: decorator
  @operator(">=") private atLeast(other: Angle): bool { return this.value >= other.like(this); }
}

/** Millimetres. */
export function mm(value: f64): Length { return new Length(value, 1); }
/** Centimetres. */
export function cm(value: f64): Length { return new Length(value, 2); }
/** Metres. */
export function m(value: f64): Length { return new Length(value, 3); }
/** Micrometres. */
export function um(value: f64): Length { return new Length(value, 5); }
/** Inches. */
export function inch(value: f64): Length { return new Length(value, 6); }
/** Feet. */
export function ft(value: f64): Length { return new Length(value, 7); }
/** Points, 72 to the inch. */
export function pt(value: f64): Length { return new Length(value, 12); }
/** Degrees. */
export function deg(value: f64): Angle { return new Angle(value, 14); }
/** Radians. */
export function rad(value: f64): Angle { return new Angle(value, 15); }
