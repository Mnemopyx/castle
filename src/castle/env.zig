//! What asc's library asks of the host (its module "env"), as the prompt and
//! `run` give it: `abort`, `trace`, the seed of `Math.random`, `console` and
//! the clocks.

const std = @import("std");
const c = @import("wamr");
const castle = @import("castle");
const Writer = std.Io.Writer;

/// WAMR has them from here on: once it is started.
pub fn register() bool {
    return c.wasm_runtime_register_natives_raw("env", &natives, natives.len);
}

pub fn unregister() void {
    _ = c.wasm_runtime_unregister_natives("env", &natives);
}

/// The memory of an instance; empty: it has none.
pub fn memory(inst: c.wasm_module_inst_t) []u8 {
    const m = c.wasm_runtime_get_default_memory(inst) orelse return &.{};
    const p: [*]u8 = @ptrCast(c.wasm_memory_get_base_address(m) orelse return &.{});
    return p[0..@intCast(c.wasm_memory_get_cur_page_count(m) * c.wasm_memory_get_bytes_per_page(m))];
}

/// Tells why WAMR ended a program.
pub fn stopped(why: []const u8, out: *Writer) Writer.Error!void {
    const before = "Exception: ";
    const from = if (std.mem.indexOf(u8, why, before)) |at| at + before.len else 0;
    try out.print("Stopped: {s}\n", .{why[from..]});
}

/// What functions of the host need of the program that is running.
pub const Call = struct { io: std.Io, out: *Writer, aborted: bool = false, failed: bool = false };
pub threadlocal var current: *Call = undefined;

var natives = [_]c.NativeSymbol{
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
};

fn native(name: [*:0]const u8, f: *const fn (c.wasm_exec_env_t, [*]u64) callconv(.c) void, signature: [*:0]const u8) c.NativeSymbol {
    return .{ .symbol = name, .func_ptr = @ptrCast(@constCast(f)), .signature = signature };
}

fn say(env: c.wasm_exec_env_t, at: u64) Writer.Error!void {
    return castle.show.text(.{ .memory = memory(c.wasm_runtime_get_module_inst(env)), .out = current.out }, @truncate(at), false);
}

fn ended(result: Writer.Error!void) void {
    result catch {
        current.failed = true;
    };
}

fn abort(env: c.wasm_exec_env_t, slots: [*]u64) callconv(.c) void {
    current.aborted = true;
    ended(tellAbort(env, slots));
    c.wasm_runtime_set_exception(c.wasm_runtime_get_module_inst(env), "abort");
}
fn tellAbort(env: c.wasm_exec_env_t, slots: [*]u64) Writer.Error!void {
    const out = current.out;
    try out.writeAll("Stopped");
    if (@as(u32, @truncate(slots[0])) != 0) {
        try out.writeAll(": ");
        try say(env, slots[0]);
    }
    if (@as(u32, @truncate(slots[1])) != 0) {
        try out.writeAll(" (");
        try say(env, slots[1]);
        try out.print(", line {d}, column {d})", .{ @as(u32, @truncate(slots[2])), @as(u32, @truncate(slots[3])) });
    }
    try out.writeByte('\n');
}

fn trace(env: c.wasm_exec_env_t, slots: [*]u64) callconv(.c) void {
    ended(tellTrace(env, slots));
}
fn tellTrace(env: c.wasm_exec_env_t, slots: [*]u64) Writer.Error!void {
    try current.out.writeAll("trace: ");
    try say(env, slots[0]);
    const n: u32 = @truncate(slots[1]);
    for (0..@min(n, 5)) |i| try current.out.print("{s}{d}", .{ if (i == 0) " " else ", ", @as(f64, @bitCast(slots[2 + i])) });
    try current.out.writeByte('\n');
}

fn log(env: c.wasm_exec_env_t, slots: [*]u64) callconv(.c) void {
    ended(say(env, slots[0]));
    ended(current.out.writeByte('\n'));
}

fn seed(_: c.wasm_exec_env_t, slots: [*]u64) callconv(.c) void {
    var bytes: [8]u8 = undefined;
    current.io.random(&bytes);
    slots[0] = @bitCast(@as(f64, @floatFromInt(std.mem.readInt(u32, bytes[0..4], .little))));
}

fn now(_: c.wasm_exec_env_t, slots: [*]u64) callconv(.c) void {
    slots[0] = @bitCast(@as(f64, @floatFromInt(std.Io.Clock.real.now(current.io).toMilliseconds())));
}

fn elapsed(_: c.wasm_exec_env_t, slots: [*]u64) callconv(.c) void {
    slots[0] = @bitCast(@as(f64, @floatFromInt(std.Io.Clock.awake.now(current.io).nanoseconds)) / 1e6);
}
