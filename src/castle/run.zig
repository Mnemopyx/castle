//! A program run once, from its first statement to its last.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("wamr");
const wamr = @import("wamr.zig");
const env = @import("env.zig");
const Writer = std.Io.Writer;

pub const Error = Allocator.Error || Writer.Error || error{NoEngine};

/// WAMR's own, beside the one in memory.
const stack = 4 * 1024 * 1024;

/// Runs the statements of a module `compile` made, which write to `out`.
/// Whether they all did; if not, why is told there. Beside asc's `env`
/// (`env.zig`) it has the functions that the caller has registered with
/// WAMR (`start` first).
pub fn run(gpa: Allocator, io: std.Io, wasm: []const u8, out: *Writer) Error!bool {
    if (!wamr.start()) return error.NoEngine;
    defer c.wasm_runtime_destroy();
    if (!env.register()) return error.NoEngine;
    defer env.unregister();
    // WAMR keeps the bytes, and writes in them.
    const bytes = try gpa.dupe(u8, wasm);
    defer gpa.free(bytes);
    var why: [160]u8 = undefined;
    const module = c.wasm_runtime_load(bytes.ptr, @intCast(bytes.len), &why, why.len) orelse {
        try out.print("Not run: {s}\n", .{std.mem.sliceTo(&why, 0)});
        return false;
    };
    defer c.wasm_runtime_unload(module);
    var call: env.Call = .{ .io = io, .out = out };
    const outer = env.current;
    env.current = &call;
    defer env.current = outer;
    // The statements are the module's start: an instance has run them.
    const inst = c.wasm_runtime_instantiate(module, stack, 0, &why, why.len);
    defer if (inst != null) c.wasm_runtime_deinstantiate(inst);
    if (call.failed) return error.WriteFailed;
    if (inst == null and !call.aborted) try env.stopped(std.mem.sliceTo(&why, 0), out);
    return inst != null;
}

test run {
    const gpa = std.testing.allocator;
    const castle = @import("castle");
    for ([_]struct { []const u8, bool, []const u8 }{
        .{ "let s = 0; for (let i = 0; i < 4; i++) s += i; console.log(s.toString());", true, "6\n" },
        .{ "console.log(\"a\"); throw new Error(\"no\"); console.log(\"b\");", false, "a\nStopped: no (main.ts, line 1, column 19)\n" },
        .{ "let a = 0; console.log((1 / a).toString());", false, "Stopped: integer divide by zero\n" },
    }) |t| {
        var made = try castle.compile(gpa, t[0], .{});
        defer made.deinit();
        var out: Writer.Allocating = .init(gpa);
        defer out.deinit();
        const fine = try run(gpa, std.testing.io, made.wasm.?, &out.writer);
        try std.testing.expectEqualStrings(t[2], out.written());
        try std.testing.expectEqual(t[1], fine);
    }
}
