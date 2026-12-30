//! AssemblyScript in, Wasm out.

const std = @import("std");
const Allocator = std.mem.Allocator;
const as = @import("assemblyscript");
const program = @import("program.zig");
const convert = @import("convert.zig");
const optimize = @import("optimize.zig");
const wasm = @import("wasm.zig");
const gom = @import("gom.zig");
const modules = @import("modules.zig");

pub const Note = convert.Note;
pub const Problem = program.Problem;
pub const Reader = program.Reader;
pub const Runtime = program.Runtime;
pub const Use = program.Use;

pub const Options = struct {
    /// What the source is called, without `.ts`: in problems, and to the
    /// host for what it declares without saying from where.
    name: []const u8 = "main",
    /// Gives it the files it imports; null: there are none.
    reader: ?Reader = null,
    /// `assert` checks nothing.
    no_assert: bool = false,
    runtime: Runtime = .incremental,
    /// The host may make objects, hold on to them and let go of them:
    /// `__new`, `__pin`, `__unpin`, `__collect` and `__rtti_base` are
    /// exported.
    export_runtime: bool = false,
    /// What names stand for in every file, in place of asc's own.
    uses: []const Use = &.{},
    /// Faster and smaller (`optimize.zig`), in more time.
    optimize: bool = false,
    /// Other files may import what it makes, without the source
    /// (`modules.zig`). All functions are in it, exported or not.
    library: bool = false,
};

pub const Compiled = struct {
    /// The source first, then the others that were read, with what of asc's
    /// library was used.
    files: []const File,
    /// The parser's, or without any of those the compiler's.
    problems: []const Problem,
    /// The module; null where there are problems.
    wasm: ?[]const u8,
    /// What names stand for and what types expressions have, by node of
    /// the trees: those the compiler reached.
    notes: convert.Notes,
    /// Its classes marked `@reflect`: what runs the module must know them.
    gom: gom.Description,
    arena: std.heap.ArenaAllocator,

    pub const File = struct {
        /// As in `Problem.file`.
        name: []const u8,
        /// As parsed, for whoever shows it.
        tree: as.Tree,
    };

    /// Writes the problems, each with the line it is in.
    pub fn tell(c: *const Compiled, out: *std.Io.Writer) std.Io.Writer.Error!void {
        for (c.problems) |p| {
            for (c.files) |f| {
                if (std.mem.eql(u8, f.name, p.file)) try problem(p, f.tree.source, out);
            }
        }
    }

    pub fn deinit(c: *Compiled) void {
        for (c.files) |f| {
            var tree = f.tree;
            tree.deinit();
        }
        c.arena.deinit();
    }
};

/// Compiles a file of AssemblyScript, with those it imports, to one module.
/// `source` must outlive what is given back.
pub fn compile(gpa: Allocator, source: []const u8, options: Options) Allocator.Error!Compiled {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var p: program.Program = .{ .a = a, .gpa = gpa, .reader = options.reader, .no_assert = options.no_assert, .runtime = options.runtime, .uses = options.uses, .resolver = .{ .a = a } };
    errdefer p.deinit();
    var making: modules.Making = .{};
    if (options.library) p.making = &making;
    var notes: convert.Notes = .empty;
    var described: gom.Description = .{};
    var bytes: ?[]const u8 = null;
    if (try p.read(options.name, source)) |file| {
        const made = try convert.convert(&p, file, options.export_runtime);
        notes = made.notes;
        described = made.gom;
        if (p.failed) return error.OutOfMemory;
        if (p.problems.items.len == 0) {
            bytes = try wasm.programBytes(a, if (options.optimize) try optimize.program(a, made.program) else made.program);
            if (options.library) bytes = try importable(gpa, a, bytes.?, source, options);
        }
    }
    const files = try a.alloc(Compiled.File, p.files.count());
    for (p.files.values(), files) |f, *to| to.* = .{ .name = f.name, .tree = f.tree.? };
    return .{ .files = files, .problems = p.problems.items, .wasm = bytes, .notes = notes, .gom = described, .arena = arena };
}

/// `module` with what others need to import it.
fn importable(gpa: Allocator, a: Allocator, module: []const u8, source: []const u8, options: Options) Allocator.Error![]const u8 {
    var makings = [2]modules.Making{ .{ .keeps = true }, .{ .keeps = true, .shift = .second } };
    var programs: [2]program.Program = undefined;
    for (&programs, &makings) |*p, *making| p.* = .{ .a = a, .gpa = gpa, .reader = options.reader, .no_assert = options.no_assert, .runtime = options.runtime, .uses = options.uses, .resolver = .{ .a = a }, .making = making };
    defer for (&programs) |*p| p.deinit();
    for (&programs) |*p| {
        const file = (try p.read(options.name, source)).?;
        _ = try convert.convert(p, file, options.export_runtime);
        if (p.failed) return error.OutOfMemory;
        std.debug.assert(p.problems.items.len == 0);
    }
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, module);
    try wasm.addCustom(&out, a, modules.section, try modules.write(a, &makings[0], &makings[1]));
    return out.items;
}

/// A problem, with the line it is in, where it is in one: a `--use` that
/// names nothing is not.
fn problem(p: Problem, source: []const u8, out: *std.Io.Writer) std.Io.Writer.Error!void {
    if (p.at.end == 0) return out.print("{f}\n", .{p});
    const at = @min(p.at.start, source.len);
    const start = if (std.mem.lastIndexOfScalar(u8, source[0..at], '\n')) |n| n + 1 else 0;
    const stop = std.mem.indexOfScalarPos(u8, source, at, '\n') orelse source.len;
    const line = std.mem.trimEnd(u8, source[start..stop], "\r");
    try out.print("{s}:{d}:{d}: {f}\n  {s}\n  ", .{ p.file, std.mem.countScalar(u8, source[0..at], '\n') + 1, at - start + 1, p, line });
    for (source[start..at]) |b| if (b == '\t') try out.writeByte('\t') else if (b & 0xc0 != 0x80) try out.writeByte(' ');
    const end = @max(at + 1, @min(p.at.end, start + line.len));
    for (at..end) |n| if (n >= source.len or source[n] & 0xc0 != 0x80) try out.writeByte('^');
    try out.writeByte('\n');
}
