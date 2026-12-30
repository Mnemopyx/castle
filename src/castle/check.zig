//! For tests: what a program writes when it is run.

const std = @import("std");
const castle = @import("castle");
const Running = @import("run.zig").Running;
const testing = std.testing;

/// What `source` writes, or is said to be wrong with it, optimized and not.
pub fn says(source: []const u8, expected: []const u8) !void {
    for ([_]bool{ false, true }) |optimize| {
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        var made = try castle.compile(testing.allocator, source, .{ .optimize = optimize });
        defer made.deinit();
        try made.tell(&out.writer);
        if (made.wasm) |w| if (try Running.start(testing.allocator, testing.io, w, made.gom, .{}, &out.writer)) |r| r.end();
        try testing.expectEqualStrings(expected, out.written());
    }
    try saysCompiled(source, expected);
}

/// The same where it is a compiled module that another file imports.
fn saysCompiled(source: []const u8, expected: []const u8) !void {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var library = try castle.compile(testing.allocator, source, .{ .library = true });
    defer library.deinit();
    // What nothing uses is compiled too, and may be wrong.
    const bytes = library.wasm orelse return;
    const read = struct {
        fn f(context: ?*anyopaque, a: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error!?[]const u8 {
            const w: *const []const u8 = @ptrCast(@alignCast(context.?));
            return if (std.mem.eql(u8, path, "main.wasm")) try a.dupe(u8, w.*) else null;
        }
    }.f;
    var made = try castle.compile(testing.allocator, "import \"./main\";", .{ .name = "first", .reader = .{ .context = @constCast(@ptrCast(&bytes)), .read = read } });
    defer made.deinit();
    try made.tell(&out.writer);
    if (made.wasm) |w| if (try Running.start(testing.allocator, testing.io, w, made.gom, .{}, &out.writer)) |r| r.end();
    try testing.expectEqualStrings(expected, out.written());
}

/// The problems of `source`, a line each.
pub fn wrong(source: []const u8, expected: []const u8) !void {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var made = try castle.compile(testing.allocator, source, .{});
    defer made.deinit();
    for (made.problems) |p| try out.writer.print("{f}\n", .{p});
    try testing.expectEqualStrings(expected, out.written());
}
