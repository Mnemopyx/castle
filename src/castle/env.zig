//! What asc's library asks of the host (its module "env"), as the prompt and
//! `run` give it: `abort`, `trace`, the seed of `Math.random`, `console` and
//! the clocks.

const std = @import("std");
const wasmtime = @import("wasmtime.zig");
const Store = wasmtime.Store;
const castle = @import("castle");
const Writer = std.Io.Writer;

/// Tells why a program was ended.
pub fn stopped(why: []const u8, out: *Writer) Writer.Error!void {
    try out.print("Stopped: {s}\n", .{why});
}

/// What functions of the host need of the program that is running.
pub const Call = struct { io: std.Io, out: *Writer, aborted: bool = false, failed: bool = false };
pub threadlocal var current: *Call = undefined;

pub const natives: wasmtime.Natives = .{ .module = "env", .all = &.{
    native("abort", abort, "(iiii)"),
    native("trace", trace, "(iiFFFFF)"),
    native("seed", seed, "()F"),
    native("console.log", log, "(i)"),
    native("console.info", log, "(i)"),
    native("console.debug", log, "(i)"),
    native("console.warn", log, "(i)"),
    native("console.error", log, "(i)"),
    native("Date.now", now, "()F"),
    native("performance.now", elapsed, "()F"),
} };

fn native(name: []const u8, f: *const fn (*Store, [*]u64) void, signature: []const u8) wasmtime.Native {
    return .{ .name = name, .f = f, .signature = signature };
}

fn say(x: *Store, at: u64) Writer.Error!void {
    return castle.show.text(.{ .memory = x.memory(), .out = current.out }, @truncate(at), false);
}

fn ended(result: Writer.Error!void) void {
    result catch {
        current.failed = true;
    };
}

fn abort(x: *Store, slots: [*]u64) void {
    current.aborted = true;
    ended(tellAbort(x, slots));
    x.fail("abort");
}
fn tellAbort(x: *Store, slots: [*]u64) Writer.Error!void {
    const out = current.out;
    try out.writeAll("Stopped");
    if (@as(u32, @truncate(slots[0])) != 0) {
        try out.writeAll(": ");
        try say(x, slots[0]);
    }
    if (@as(u32, @truncate(slots[1])) != 0) {
        try out.writeAll(" (");
        try say(x, slots[1]);
        try out.print(", line {d}, column {d})", .{ @as(u32, @truncate(slots[2])), @as(u32, @truncate(slots[3])) });
    }
    try out.writeByte('\n');
}

fn trace(x: *Store, slots: [*]u64) void {
    ended(tellTrace(x, slots));
}
fn tellTrace(x: *Store, slots: [*]u64) Writer.Error!void {
    try current.out.writeAll("trace: ");
    try say(x, slots[0]);
    const n: u32 = @truncate(slots[1]);
    for (0..@min(n, 5)) |i| try current.out.print("{s}{d}", .{ if (i == 0) " " else ", ", @as(f64, @bitCast(slots[2 + i])) });
    try current.out.writeByte('\n');
}

fn log(x: *Store, slots: [*]u64) void {
    ended(say(x, slots[0]));
    ended(current.out.writeByte('\n'));
}

fn seed(_: *Store, slots: [*]u64) void {
    var bytes: [8]u8 = undefined;
    current.io.random(&bytes);
    slots[0] = @bitCast(@as(f64, @floatFromInt(std.mem.readInt(u32, bytes[0..4], .little))));
}

fn now(_: *Store, slots: [*]u64) void {
    slots[0] = @bitCast(@as(f64, @floatFromInt(std.Io.Clock.real.now(current.io).toMilliseconds())));
}

fn elapsed(_: *Store, slots: [*]u64) void {
    slots[0] = @bitCast(@as(f64, @floatFromInt(std.Io.Clock.awake.now(current.io).nanoseconds)) / 1e6);
}
