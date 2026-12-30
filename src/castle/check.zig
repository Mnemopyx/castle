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
