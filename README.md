# Castle

An AssemblyScript compiler in Zig: AssemblyScript in, WebAssembly out, with [Wasmtime](https://github.com/bytecodealliance/wasmtime) to run it (since 2026-12-30; before, WAMR). It needs neither Node nor asc, and does what asc 0.28.21 does. What it adds, for programs that ask for it, is called GravenScript for now (Mnemopyx, 2026-12-25): [below](#gravenscript). Beside the library there is `castle`: AssemblyScript at a prompt, a compiler for files, and a language server for editors.

It began in [Graven](https://github.com/Mnemopyx/graven) (Mnemopyx, 2026-12-22), which compiles its sheets' formulas and its extensions with it, and has had a repository of its own since 2026-12-25. Design: https://claude.ai/artifact/MS5YoSxon1JS72eZUNxmtL.

```sh
zig build -Doptimize=ReleaseSafe          # zig-out/bin/castle, and castle-compile (no prompt, no Wasmtime)
./zig-out/bin/castle                      # asks for AssemblyScript
./zig-out/bin/castle file.ts -O -o file.wasm
./zig-out/bin/castle run file.ts          # runs it
zig build test                            # silent: all passed
```

Zig 0.17.0. The modules a program may take: `castle` (the compiler), `castle_run` (runs what it makes: `run` a program, `Running` one that stays, `Prompt` a statement at a time), `assemblyscript` ([the parser](src/assemblyscript/README.md)), `line` (a line edited at a terminal, with history).

## The compiler

A language of your own can use its back half: it hands over a tree (`tree.zig`, where the rules are), as Graven's formulas do. What follows is about AssemblyScript.

`compile(gpa, source, options)` gives the module, or the problems; with either, the trees of the files read and notes of what its names stand for and what types its expressions have.

| File of `src/castle` | Holds |
|---|---|
| `compile.zig` | `compile`: parse, convert, write |
| `program.zig` | the files, by way of the `Reader` that `options` names, and what each declares, imports and exports |
| `resolve.zig` | asc's resolver: what a name or an expression stands for, and of what type; classes and functions made for given type arguments |
| `class.zig` | a class made so: its fields' places, methods, operators, what it extends and implements |
| `std/` | asc's own library, unchanged ([NOTICE](src/castle/std/NOTICE.md)) |
| `builtins.zig` | what asc's compiler does itself: `clz`, `load`, `memory.fill` … |
| `convert.zig` | the parser's tree to the Wasm-shaped one, in one pass, asc's functions one for one: types, names, asc's rules and problems |
| `objects.zig` | classes, strings and arrays as they lie in memory: constructors, literals, templates, functions as values, which method answers |
| `stack.zig` | the stack in memory where the collector finds what functions hold |
| `session.zig`, `show.zig` | a program written a statement at a time, and values as text |
| `prompt.zig` | the same run by Wasmtime (in `castle_run`) |
| `runner.zig`, `wasmtime.zig` | formulas' engine, and what the rest and a host with Wasm of its own need of Wasmtime (in `castle_run`): [below](#running-wasm) |
| `run.zig`, `env.zig` | a whole program run once, and what asc's library asks of its host (in `castle_run`) |
| `analysis.zig` | what a source says about itself, for editors: its problems, what each name is, where it is used, what could be written |
| `dispatch.zig` | several versions of a function or an operator, and which one a call means: [below](#versions-of-a-function) |
| `units.zig` | units of numbers, `f64<mm>`: [below](#units) |
| `crossing.zig`, `calls.zig` | the units of a module's functions, written into it, and calls with them (in `castle_run`) |
| `gom.zig`, `gom4z.ts`, `gom_host.zig` | classes marked `@reflect` compiled, what `"gom4z"` gives, and the host's half (in `castle_run`): [below](#reflect-classes) |
| `modules.zig` | compiled modules that other files import without their source: [below](#compiled-modules) |
| `shared.zig` | type information that Zig and scripts share (in `castle_run`): [below](#type-information) |
| `types.zig` | the types, and which goes where |
| `flow.zig` | what is known at a place in a function: does it go on, what is assigned, what may have bits above a small type |
| `fold.zig` | values known when compiling |
| `optimize.zig` | with `Options.optimize`: the same program, faster and smaller |
| `ir.zig`, `wasm.zig` | the Wasm-shaped tree, and it written as a module |

## Optimized

`Options.optimize` (`-O` at the command line) puts small functions, and larger ones called from one place, in where they are called, then takes out what is known, never used or never reached. Wasmtime does little of that between functions; loops are left as they are. The module does what it did, the memory it leaves included: `zig build asc` runs every program both ways.

On the seven small programs of the trial of 2026-12-22, in WAMR's Fast JIT then (2026-12-25), it is as fast as asc's `-O`: 1.0 to about 4.5 times as fast as without. Their module is 16.8 KB (20.3 without, asc's 14.9).

## So far

The language as asc has it, but for what is listed below. As with asc, a function nothing exports or calls is not looked at.

- **Classes:** fields, constructors, accessors, `static`, operators, inheritance, `abstract`, interfaces, `instanceof`, casts, `@unmanaged`, object literals.
- **Generics:** functions, classes, type aliases, with their arguments given or found from the call.
- **Enums**, with their names as strings.
- **Functions as values**, without closures (asc has none).
- **asc's library:** `String`, templates, `Array`, `StaticArray`, `Map`, `Set`, typed arrays, `ArrayBuffer`, `DataView`, `Date`, `console`, `Error`, `process` and the rest. It is asc's own code, compiled where a program uses it.
- **`throw` and `assert`** stop the program by way of `env.abort(message, file, line, column)`, as with asc.

- **Several files:** `import` and `export` in all their forms, one module made of them. The host hands over their text (`Reader`); paths are looked up as asc does.
- **Namespaces**, and `@inline`, `@lazy`, `@global`.
- **The host's functions and variables:** `declare function log(x: f64): void`, from the module named after the file, or as `@external("module", "name")` says. The module exports its `memory`, as asc's do.
- **Names that stand for something else** (`Options.uses`, asc's `--use`): `abort=host/stopped` has a program tell a function of its own what went wrong.
- **`Math`, `Mathf`, `**`, and `%` of floats:** asc's own code, compiled from its library where a program uses it, so the results are asc's to the last bit. `Math.random` asks the host for a seed (`env.seed`), and `JSMath` is the host's.
- **Built-in functions on numbers and memory:** `sizeof`, `isInteger`, `clz`, `select`, `reinterpret`, `load`, `store`, `memory.size`, `grow`, `copy`, `fill`, `data` and the like, and `i32.load8_u` and the like.

Objects are where asc puts them, headers, type numbers and all, so what reads a module's memory (asc's loader, `__rtti_base`) can read these.

**Memory** is looked after by one of asc's own runtimes (`Options.runtime`):

- `incremental`, the usual one: objects nothing points to are freed, a little at a time as the program makes others. What a function holds is on a stack of 32 KB in memory (`stack.zig`); a program that calls too deep for it stops with "stack overflow".
- `minimal`: the same, but only when `__collect()` is called, and then what a running function holds is freed too unless it is `__pin`ned.
- `stub`: nothing is freed.

A host that makes objects or keeps them needs `Options.export_runtime`: `__new`, `__pin`, `__unpin`, `__collect` and `__rtti_base` are exported.

"Not implemented" at its place: SIMD (`v128`), threads (`atomic`), references of the host's (`externref`). asc's warnings are not given. Planned, but not soon: SIMD, as asc has it (Mnemopyx, 2027-01-01).

## At a prompt

`castle` asks for AssemblyScript and runs each statement when its last line is there (`app/`; a program uses `Prompt` of `castle_run`):

```
> let a = [1, 2]
> function add(n: i32): i32[] {
…   a.push(n); return a;
… }
> add(3)
[1, 2, 3]
```

There is no interpreter of AssemblyScript: `Session` compiles each statement to a small module of its own, with copies of the earlier functions it uses. Variables are at places in memory, not Wasm globals, in the one memory that all the modules share, with all objects in it, collector's state included. It is the host's, and each module imports it (`Session.memory`); `Prompt` writes a module's data there. Statements are compiled by Winch, Wasmtime's compiler in one pass, since most run once: 1,000 small ones take about 4 s in a release build (2026-12-30), however much is in memory. Each stays loaded, some KB, until the prompt ends.

- **A line** is edited with linenoise's keys and Up brings back the lines before, also of earlier runs (`src/line`; `castle --help` lists the keys). Each line of a longer statement is one of its own there. Ctrl+C gives up what is typed and the statement that is open.
- **A value** is written as text, without the program's `toString`: `P { x: 3.0 }`.
- **A name declared again** hides the earlier one, namespaces too (they are not merged). Functions called from then on see the new one; one held as a value (`let f = sum`), and objects of an earlier class, stay as they were.
- **A function is looked at when it is called**, as with asc, so it may name what is declared later, and its mistakes show then, with its own text.
- **A mistake** leaves the program as it was: the compiler takes in the earlier statements again, without running them (some 0.1 ms each).
- **A statement that stops** (`throw`, an index out of range, too deep a stack) keeps what it did by then, but declares nothing.
- **The host** has `console.log` and its kin, `trace`, `Date.now`, `performance.now` and the seed of `Math.random`.
- A statement ends at the first line end where it can: `else`, or a line that starts with a point, must begin on the line before.
- Variables, texts and the stack have the memory's first megabyte; a session that needs more is told so.
- An endless loop is ended only with the program (Ctrl+C).

## In an editor

`castle lsp` (`app/lsp.zig`) is a language server on standard input and output (Language Server Protocol 3.17), for any editor that takes one:

- **Problems** as the text changes: those asc tells, as errors, and as warnings those in code that nothing uses, which asc never looks at. While the syntax is wrong, only that is told, as with asc.
- **What a name is** (its declaration, type, and the comment before it), where it is declared and where it is used, also through imports; what a file has in it.
- **What could be written**: names and members, also in a statement half written, and what a call takes.
- asc's own library is shown from copies written to a cache folder of the user's (`~/.cache/castle/lib`).

Neovim (0.8 or later), in its `init.lua`:

```lua
vim.api.nvim_create_autocmd("FileType", { pattern = "typescript", callback = function()
  vim.lsp.start({ name = "castle", cmd = { "castle", "lsp" }, root_dir = vim.fn.getcwd() })
end })
```

Helix, in `languages.toml` (its documented form; not tried):

```toml
[language-server.castle]
command = "castle"
args = ["lsp"]

[[language]]
name = "typescript"
language-servers = ["castle"]
```

AssemblyScript has TypeScript's file ending, so an editor's TypeScript server is better off in such a folder. VS Code needs an extension to start a server; there is none yet.

Each open file is a program of its own with what it imports, as they are in the editor. So uses of a name are found in open files and what they import, not in others. In what has type parameters and is not used, types are known only as far as they are written. There is no renaming.

The compiler does the work: `Program.study` makes it write down what each name stands for and go on past problems, into what the module does not use. asc's library stays parsed from one time to the next (`Shelf`): a small file takes about 1 ms, 22 without (2026-12-25, release build). `zig build damage` damages programs at random and asks about each: 11,000, made from asc's tests, without a crash.

## Running Wasm

`castle_run` runs everything on [Wasmtime](https://wasmtime.dev) 52.0.1, its released C library: a package for each target (Linux and macOS on x86-64 and ARM, Windows on x86-64), linked in whole. Only a Debug build on Linux finds it as a shared library, in the package, since Zig's own linker does not read the archive. `wasmtime.zig` is all that touches its interface, and any Wasm may be run with it, not only Castle's:

```zig
const Store = wasmtime.Store;
fn twice(_: *Store, slots: [*]u64) void {
    slots[0] *= 2;
}

const l: *wasmtime.Linker = try .init(gpa, .fast, &.{
    .{ .module = "host", .all = &.{.{ .name = "twice", .signature = "(i)i", .f = twice }} },
});
var why: wasmtime.Why = .{};
const m = wasmtime.Module.load(bytes, .fast, &why) orelse return refused(why.told());
const x: *Store = try .init(gpa, l); // memory, an instance; one thread's at a time
if (!x.instantiate(m)) return refused(x.why());
var slots = [_]u64{21};
if (!x.call(x.function("f", "(i)i").?, &slots)) return refused(x.why());
```

- **Two compilers:** `.fast` (Cranelift) for what runs often: formulas, programs, a host's modules. `.quick` (Winch) for what runs once, or must be there at once: 63 KB in 10 ms, not 65. They start no threads.
- **A host's function** gets its arguments in 64-bit slots and gives its result in the first. `Store.at` checks an address of the program's; `Store.fail` stops the program with a reason, and the first reason given is the one told.
- **`Store.stop`**, from any thread, ends what a store is running at its next turn of a loop or call; the program's other stores go on.
- What traps (memory outside its own, dividing by zero, a stack too deep) stops the call with a reason, and the store may be called again.
- A module Wasmtime cannot link, because the host lacks what it imports or has it with another signature, is not started, and the reason names it.

## GravenScript

What Castle adds to AssemblyScript. The name is for now. All of it is asked for, by a mark that asc refuses or by importing from `"gom4z"`: a program that does neither means what it means to asc, and has nothing of this in its module. (Mnemopyx, 2026-12-22 and 2026-12-25; design: https://claude.ai/artifact/SB74SXMKEJoh5jbqkF9w6R.)

### Versions of a function

```ts
@multi function distance(a: Point, b: Point): f64 { … }
@multi function distance(a: Point, b: Line): f64 { … }
@operator("*") function scale(k: f64, v: Vec): Vec { … }
```

- **A call means one version**, picked while compiling by the types of all its arguments: the one that fits closest. One is closer than another where none of its parameters fits worse and one fits better; a type written out is closer than a type parameter. Neither their order nor what they give matters. Where two suit equally well, or none does, the call is not compiled, and is told which there are.
- **Every version is marked `@multi`.** A name declared twice without it is the mistake it is to asc.
- **Operators** may be functions outside classes, also with a number on the left. They are looked for in the files of the classes and units they are for, in `"gom4z"`, and in the file that uses them.
- **Declared types decide.** Where a closer version is for a class that the object may be when the program runs, the call is not compiled either: `x as Point` says which is meant.
- **Several exported** are named with what they take: `distance(Point,Line)`.
- **At the prompt** a version adds to those before it, or takes the place of one that takes the same. In an editor, a call leads to the version it means.

### Units

```ts
import { mm, inch, s, Mul, Div, convert } from "gom4z";

const w = 60 * mm;                                    // f64<mm>; mm(60) is the same
const h: f64<inch> = 2 * inch;
const area = w * convert<mm>(h);                      // f64<Mul<mm, mm>>
const plain = w as f64;                               // 60
function twice<U>(x: f64<U>): f64<U> { return x + x; }  // in any unit
@unit const hand = 4 * inch;                          // one of your own
```

- **A unit is part of a number's type** and gone once compiled: `60 * mm` is 60. Any type of number may have one.
- **Nothing is converted by itself.** `w + h` is not compiled, nor is `w + 5`; `convert<mm>(h)` converts, `w as f64` takes the unit away, and `5 as f64<mm>` gives one. A `0` written alone goes with any unit.
- **What `+`, `*` and the others give** is said by versions of them in `gom4z.ts`. `Mul` and `Div` are compared by what they come to: an area by a length is a length.
- `Length`, `Area`, `Volume` and `Angle` are names for `f64<mm>`, `f64<Mul<mm, mm>>`, … and `f64<deg>`. `hasUnit`, `sameKind`, `scaleOf` and `symbolOf` tell a function with type parameters what it was given.

**Between a program and its host** (`castle_run`) a number crosses without its unit, which the module says once: a custom section, `castle.types`, has a line for each imported or exported function with units (`crossing.zig` has the form). `Running` reads it:

```zig
const area = try running.function("area", &.{});       // found by name: checked at each call
const q = try area.call(&.{ .of(60, units.mm), .of(1.5, units.inch) }, .convert);  // or .exact
const known = try running.typed(fn (Mm, Mm) Mm2, "area"); // Mm = gom4z.units.Number(f64, "mm"): checked here
const x = try known.call(.{ Mm.of(60), Mm.of(40) });
```

`Running.startWith` takes what the host's own functions give, and does not run a program that takes them to be in another unit.

### Points, directions and transforms

```ts
import { mm, deg, Point2, Direction2, Transform2 } from "gom4z";

const place = Transform2.translate(60 * mm, 0) * Transform2.rotate(30 * deg);  // turned first, then moved
const corner = place * new Point2(10 * mm, 0);        // where a point goes
const edge = place * new Direction2(1, 0);            // where a direction points then: turned, not moved
const back = place.inverse() * corner;                // (10, 0) mm
```

- **`Point2`, `Point3`, `Direction2`, `Direction3`, `Transform2`, `Transform3`** are gom4z's, by its names and rules (`transform.zig` there): `translate`, `rotate`, `scale`, `skew` (in the plane), `frame`, `inverse`, `about(point)`, `det`, `rigid`, `in3`. In space `rotate` takes an axis: `Transform3.rotate(new Direction3(0, 0, 1), 30 * deg)`. Quarter turns are exact. None of them changes once made.
- **A point's lengths are millimetres**: another unit is converted where the point is made, `convert<mm>(2 * inch)`. An angle may be in any unit of angle. A direction's numbers have no unit.
- **What cannot be done stops the program**, with a message: undoing a transform that flattens (`valid` tells), turning about a direction 0 long.
- **They lie in memory as gom4z's do**, unit and all, so a host reads one in place. A field of a `@reflect` class that is one is gom4z's own value, in its type table; the program is given a copy, in millimetres.

### `@reflect` classes

```ts
import { $prop, $derived, Length, Area, mm } from "gom4z";

@reflect export class Plate {
  width: Length = $prop(60 * mm, 10 * mm, 200 * mm);   // a parameter, and its limits
  height: Length = $prop(20 * mm);
  holes: i32 = $prop(4, 1, 12);
  pitch: Length = $derived(this.width / this.holes);
  area: Area = $derived(this.width * this.height);
}
```

```
$ castle run plate.ts width=3.5in holes=6
Plate
  width   3.5 in  (10 mm to 200 mm)
  height  20 mm
  holes   6  (1 to 12)
  pitch   14.8167 mm
  area    1778 mm²
```

- **The tag alone** gives a class an entry in the type table, its name and fields, and lets [other modules import it](#compiled-modules). Its objects stay in Wasm's memory, as fast as any. The rest of this list is about a class that has one of `$prop`, `$state` and `$derived`, or extends one that does.
- **The objects are [gom4z](https://github.com/Mnemopyx/gom4z)'s**, in the host's memory: its type table names their fields, its reactive layer follows them. A field is read and written by calls to the host's module `"gom"`; what else a program makes is in Wasm's memory as always. A class that extends one marked `@reflect` is marked too, and does not declare a field again.
- **`$state(value)`** is what others follow. **`$prop(value, min, max)`** is state meant to be set from outside; its limits are the class's, the same for every object. **`$derived(expression)`** is worked out when it is read and something it read has changed, and is itself read-only. It cannot write state: told when compiling where it does so itself, when running where a function it calls does. A field with none of them is a plain one, which nothing follows.
- **A value set from outside** keeps the unit it was given, and the program reads it in the field's: `width=3.5in` is 88.9 to it. One of another kind is refused.
- **A host** compiles as always and is told of the classes in `Compiled.gom`. `castle_run`'s `Running` runs the program and keeps it; its `gom` makes objects (`create`), finds fields, sets and shows them. `gom.Gom` does this over a registry and reactive layer of the host's own.

Not there: effects, `60 mm` for `60 * mm`, `"gom4z"` at the prompt, and letting go of an object before the program ends.

### Compiled modules

```
$ castle-compile curves.ts -o curves.wasm --library
```

A file may then `import { Curve, area } from "./curves"` with only `curves.wasm` there. What it can do is what it could do with the source: extend the classes, override their methods, add versions of a `@multi` function, and be compiled with `--library` in turn. Each call is still picked while compiling, and all goes into one module.

- **Nothing else is written for it:** no header. `curves.wasm` runs as before; one section more, `castle.module`, says what is in it.
- **What is in it as compiled code:** functions and methods. **As text:** generic functions, `@inline` ones, first values and the file's own statements, since an importer has to compile those anew.
- **A class** that others import is marked `@reflect`, and so is one that an exported function takes or gives; so is a class that extends one of those. Functions need no mark.
- **Only imports count.** A file sees the versions that what it imports has or brings. A module keeps what it chose when it was compiled: a version added later is for the files that see it. Methods are different, as always: one overridden in a later file answers everywhere.
- **Compiled against another version** of a class than the one there: refused, and the class is named.

### Type information

```ts
import { typeInfo, TypeInfo } from "gom4z";

const t = typeInfo<Plate>();
for (let i = 0; i < t.fields.length; i++) {
  const f = t.fields[i];
  console.log(`${f.name}: ${f.typeName} ${f.rune}`);   // width: f64<mm> prop
}
TypeInfo.find("curves/Curve");                          // or null
```

There is one block of it (gom4z's `typeinfo.zig` has its form). Zig writes it, and every program that asks reads it in place, without a copy: the host's types first, then each program's `@reflect` classes, by numbers that never change. `Running.start` with the same `world` gives several programs one block.

- **It cannot be written by a program.** It is a second memory of the module's, whose pages are mapped to be read only; Zig has a mapping of its own. A store there stops the call with an error, and the program can be called again.
- **But `memory.fill` or `memory.copy` into it ends the whole process**, since Wasmtime does not recover from a fault in those. Castle never writes either for that memory. Do not give it to a module from elsewhere without looking for them first.
- **A program that does not ask** has one memory and the module it always had.
- 16 MB, for 65,536 types, is set aside; what is used takes memory. Not there: the functions of a class, its version hashes, and calls from Zig to a script's methods or through a script's interface.

## The same as asc, mistakes included

asc is the one main AssemblyScript compiler, so what it does is what is right: Castle starts out bug-for-bug compatible (Mnemopyx, 2026-12-24). Where asc looks wrong, copy it; do not correct it. Some of what is copied:

- What a small integer may hold above its type is not followed through `break` and `continue`: `let x: u8 = 1; while (true) { x += 255; if (a) break; x = 0; … } return x;` returns 256. Nor through every `return` (only the last counts), nor when the right operand assigns to the left (`x / (x = 2)`); and `x & -2` counts as fitting any small type.
- After a `switch` whose case has a conditional `break` before a `return` or `continue`, the statements that follow are left out. If that leaves a function with the `switch` alone and it wants a value, the function traps.
- `18446744073709551615` as a float is -1.
- `<i32>f(a);` as a statement is an error when `f` has a parameter left out whose initializer is no literal.
- After an operand of `&&`, `||` or `?:` that does not go with the other, a `return` further on is not seen: a second problem says the function must return a value.
- A condition is worked out when compiling only up to 50 deep.

## Checked against asc

`zig build asc -- <a built assemblyscript package> [programs] [seed]` compiles the same programs with both, and compares problems (number, place, text), what every exported function returns for many arguments, what the modules call of the same host, and the whole of their memory. With asc 0.28.21 (2026-12-25) these agree: the 640 cases of `bench/asc/cases.txt`, with the collector and without, every function of `Math` and `Mathf` over thousands of values, random programs, and the programs asc itself is tested with (its repository's `tests/compiler`, but those that want other options, and four that never end or name what Castle lacks). What still differs: Castle's modules are compared as they come and optimized.

- Where asc makes a module and then refuses it itself ("validate error": a `switch` as above with statements before it), Castle gives a module.
- A mistake in a function inlined twice is told once (asc: twice).
- Which function a problem names for a parameter that is a constant, where asc met it first by way of the function it makes for missing arguments (`f@varargs`): 4 of 800 random programs.
- A type used as a value is one problem; asc gives two.

## Licence

LGPL-3.0-or-later ([COPYING.LESSER](COPYING.LESSER), [COPYING](COPYING)). What is derived from AssemblyScript is under Apache-2.0, and its library here is its own ([NOTICE.md](NOTICE.md)).
