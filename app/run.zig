//! `castle run`: a file compiled and run, and what its class marked `@reflect`
//! has shown, its parameters as the command line sets them.

const std = @import("std");
const castle = @import("castle");
const castle_run = @import("castle_run");
const files = @import("files.zig");
const Running = castle_run.Running;
const Gom = castle_run.gom.Gom;

pub const help =
    \\  castle run <file.ts> [name=value …]
    \\                    runs a file; then one of the class marked @reflect that it
    \\                    exports is made, its $prop fields set to what is
    \\                    given, and its fields are shown:
    \\                    castle run plate.ts width=90 thick="0.5 in"
    \\      --class <Name>       that one, where it exports several
    \\      --lib <folder>       as below
    \\
;

pub fn run(gpa: std.mem.Allocator, io: std.Io, args: []const []const u8, out: *std.Io.Writer) !bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var libraries: std.ArrayList([]const u8) = .empty;
    var values: std.ArrayList([]const u8) = .empty;
    var source: ?[]const u8 = null;
    var class: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const x = args[i];
        const lib = std.mem.eql(u8, x, "--lib");
        if (lib or std.mem.eql(u8, x, "--class")) {
            i += 1;
            if (i == args.len) return files.refused(out, "{s}: of what?", .{x});
            if (lib) try libraries.append(a, args[i]) else class = args[i];
        } else if (std.mem.startsWith(u8, x, "-")) {
            return files.refused(out, "{s}: not an option", .{x});
        } else if (std.mem.indexOfScalar(u8, x, '=') != null) {
            try values.append(a, x);
        } else if (source == null) source = x else return files.refused(out, "{s}: one file at a time", .{x});
    }
    const file = source orelse return files.refused(out, "run what?", .{});
    const folders: files.Folders = .{ .io = io, .libraries = libraries.items };
    const text = std.Io.Dir.cwd().readFileAlloc(io, file, a, .unlimited) catch |e| return files.refused(out, "{s}: {t}", .{ file, e });
    var made = try castle.compile(gpa, text, .{ .name = file, .reader = folders.reader() });
    defer made.deinit();
    try made.tell(out);
    const r = try Running.start(gpa, io, made.wasm orelse return false, made.gom, .{}, out) orelse return false;
    defer r.end();
    const chosen = blk: {
        var found: ?u32 = null;
        for (made.gom.classes, 0..) |k, n| {
            if (!k.made or (class != null and !std.mem.eql(u8, class.?, k.name))) continue;
            if (found) |f| {
                return files.refused(out, "it exports several classes marked @reflect ({s}, {s}): which, with --class?", .{ made.gom.classes[f].name, k.name });
            }
            found = @intCast(n);
        }
        break :blk found;
    } orelse {
        if (class) |k| return files.refused(out, "{s}: no class marked @reflect that it exports, made without arguments", .{k});
        if (values.items.len > 0) return files.refused(out, "{s}: it exports no class marked @reflect that is made without arguments", .{values.items[0]});
        return true;
    };
    const g = &r.gom;
    const obj = g.create(chosen) catch |e| return stopped(r, e, out);
    for (values.items) |x| {
        const at = std.mem.indexOfScalar(u8, x, '=').?;
        const name = x[0..at];
        const f = g.field(obj, name) orelse return files.refused(out, "{s} has no parameter {s}", .{ g.classes[chosen].name, name });
        if (f.role != .prop) return files.refused(out, "{s} is not a parameter: only what $prop declares is set from outside", .{name});
        g.set(obj, f, x[at + 1 ..]) catch |e| switch (e) {
            error.OutOfRange => {
                try out.print("castle: {s}: not in ", .{x});
                try f.limits(out);
                try out.writeByte('\n');
                return false;
            },
            error.DimensionMismatch, error.UnknownUnit, error.BadNumber => return files.refused(out, "{s}: not a value of {s}", .{ x, kind(f) }),
            else => return files.refused(out, "{s}: {t}", .{ x, e }),
        };
    }
    return show(g, obj, chosen, out) catch |e| stopped(r, e, out);
}

fn kind(f: *const Gom.Field) []const u8 {
    return switch (f.holds) {
        .quantity => |u| u.symbol(),
        .number => |n| @tagName(n),
        else => "that",
    };
}

fn stopped(r: *Running, e: anyerror, out: *std.Io.Writer) !bool {
    if (e == error.Stopped) {
        try r.stopped();
        return false;
    }
    return files.refused(out, "{t}", .{e});
}

/// What a class above declares first.
fn show(g: *Gom, obj: anytype, class: u32, out: *std.Io.Writer) !bool {
    var above: [64]u32 = undefined;
    var n: usize = 0;
    var next: ?u32 = class;
    while (next) |k| : (next = g.classes[k].parent) {
        if (n == above.len) break;
        above[n] = k;
        n += 1;
    }
    var wide: usize = 0;
    for (above[0..n]) |k| for (g.classes[k].fields) |x| {
        if (g.fields[x].shown()) wide = @max(wide, g.fields[x].name.len);
    };
    try out.print("{s}\n", .{g.classes[class].name});
    while (n > 0) {
        n -= 1;
        for (g.classes[above[n]].fields) |x| {
            const f = &g.fields[x];
            if (!f.shown()) continue;
            try out.print("  {s}", .{f.name});
            try out.splatByteAll(' ', wide - f.name.len + 2);
            try g.show(obj, f, out);
            if (f.role == .prop and (f.min != null or f.max != null)) {
                try out.writeAll("  (");
                try f.limits(out);
                try out.writeByte(')');
            }
            try out.writeByte('\n');
        }
    }

    return true;
}
