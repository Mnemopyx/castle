//! Files of AssemblyScript to Wasm modules, from the command line: what
//! `castle <file.ts>` does, and `castle-compile`, which builds may run.

const std = @import("std");
const Allocator = std.mem.Allocator;
const castle = @import("castle");

pub const help =
    \\  castle <file.ts> -o <file.wasm>
    \\                    compiles a file, with those it imports, to one module
    \\      -O                   faster and smaller
    \\      --library            other files may import what it makes, without
    \\                           this source: import { x } from "./file"
    \\      --lib <folder>       has files that are imported by name alone:
    \\                           import { x } from "shapes"
    \\      --use <name>=<what>  in every file `name` is what is declared as `what`,
    \\                           for example abort=host/stopped
    \\      --runtime <which>    incremental (the usual), minimal or stub
    \\      --export-runtime     the host may make objects
    \\      --no-assert          `assert` checks nothing
    \\
    \\Files are named from the current folder, as asc does.
    \\
;

/// Files from the current folder; what is imported by its name alone, from
/// the folders of `libraries`.
pub const Folders = struct {
    io: std.Io,
    libraries: []const []const u8 = &.{},

    pub fn reader(f: *const Folders) castle.Reader {
        return .{ .context = @ptrCast(@constCast(f)), .read = read };
    }

    fn read(context: ?*anyopaque, a: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
        const f: *const Folders = @ptrCast(@alignCast(context.?));
        const start = "~lib/";
        if (!std.mem.startsWith(u8, path, start)) return f.file(a, path);
        for (f.libraries) |l| {
            if (try f.file(a, try std.fs.path.join(a, &.{ l, path[start.len..] }))) |text| return text;
        }
        return null;
    }

    fn file(f: *const Folders, a: Allocator, path: []const u8) Allocator.Error!?[]const u8 {
        return std.Io.Dir.cwd().readFileAlloc(f.io, path, a, .unlimited) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            else => null,
        };
    }
};

/// Does what `args` (without the program's name) ask for; whether all went
/// well. What did not is told in `out`.
pub fn run(gpa: Allocator, io: std.Io, args: []const []const u8, out: *std.Io.Writer) !bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var uses: std.ArrayList(castle.Use) = .empty;
    var libraries: std.ArrayList([]const u8) = .empty;
    var folders: Folders = .{ .io = io };
    var options: castle.Options = .{ .reader = folders.reader() };
    var source: ?[]const u8 = null;
    var to: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const flag = std.meta.stringToEnum(enum { @"-o", @"-O", @"--library", @"--lib", @"--use", @"--runtime", @"--export-runtime", @"--no-assert" }, arg) orelse {
            if (std.mem.startsWith(u8, arg, "-")) return refused(out, "{s}: not an option", .{arg});
            if (source != null) return refused(out, "{s}: one file at a time", .{arg});
            source = arg;
            continue;
        };
        switch (flag) {
            .@"--export-runtime" => options.export_runtime = true,
            .@"-O" => options.optimize = true,
            .@"--no-assert" => options.no_assert = true,
            .@"--library" => options.library = true,
            else => {
                i += 1;
                if (i == args.len) return refused(out, "{s}: of what?", .{arg});
                const x = args[i];
                switch (flag) {
                    .@"-o" => to = x,
                    .@"--lib" => try libraries.append(a, x),
                    .@"--runtime" => options.runtime = std.meta.stringToEnum(castle.Runtime, x) orelse
                        return refused(out, "{s}: not a runtime", .{x}),
                    else => {
                        const at = std.mem.indexOfScalar(u8, x, '=') orelse return refused(out, "{s}: not <name>=<what>", .{x});
                        try uses.append(a, .{ .name = x[0..at], .what = x[at + 1 ..] });
                    },
                }
            },
        }
    }
    const path = source orelse return refused(out, "no file to compile", .{});
    const wasm = to orelse return refused(out, "no -o <file.wasm>", .{});
    const cwd = std.Io.Dir.cwd();
    const text = cwd.readFileAlloc(io, path, a, .unlimited) catch |e| return refused(out, "{s}: {t}", .{ path, e });
    options.name = path;
    options.uses = uses.items;
    folders.libraries = libraries.items;
    var made = try castle.compile(gpa, text, options);
    defer made.deinit();
    try made.tell(out);
    const bytes = made.wasm orelse return false;
    cwd.writeFile(io, .{ .sub_path = wasm, .data = bytes }) catch |e| return refused(out, "{s}: {t}", .{ wasm, e });
    return true;
}

pub fn refused(out: *std.Io.Writer, comptime why: []const u8, args: anytype) !bool {
    try out.print("castle: " ++ why ++ "\n", args);
    return false;
}
