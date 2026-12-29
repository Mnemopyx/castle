//! AssemblyScript a line at a time: each statement compiled (`Session`) and
//! run by WAMR when its last line is there, its value and what it says to
//! the host written as text.
//!
//!     var p: Prompt = try .init(gpa, io, .{});
//!     defer p.deinit();
//!     const more = try p.line("let x = 2;\n", out); // it wants more lines
//!
//! One thread's: WAMR runs on the one that calls.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("wamr");
const as = @import("assemblyscript");
const castle = @import("castle");
const wamr = @import("wamr.zig");
const env = @import("env.zig");
const Session = castle.Session;
const Writer = std.Io.Writer;

pub const Prompt = struct {
    gpa: Allocator,
    io: std.Io,
    session: Session,
    lines: as.Lines,
    /// The module whose memory all statements share.
    base: Loaded,
    /// WAMR's stack and the like, which goes from statement to statement.
    env: c.wasm_exec_env_t,

    pub const Error = Allocator.Error || Writer.Error || error{NoEngine};

    const Loaded = struct {
        bytes: []u8,
        module: c.wasm_module_t = null,
        inst: c.wasm_module_inst_t = null,

        fn drop(l: *const Loaded, gpa: Allocator, shares: bool) void {
            if (l.inst != null) wasm_runtime_deinstantiate_internal(l.inst, shares);
            if (l.module != null) c.wasm_runtime_unload(l.module);
            gpa.free(l.bytes);
        }
    };

    /// WAMR's own, beside the one in memory.
    const stack = 4 * 1024 * 1024;

    pub fn init(gpa: Allocator, io: std.Io, options: Session.Options) Error!Prompt {
        if (!wamr.start()) return error.NoEngine;
        errdefer c.wasm_runtime_destroy();
        if (!env.register()) return error.NoEngine;
        errdefer env.unregister();
        var why: [160]u8 = undefined;
        const base = try load(gpa, &Session.memory, null, null, &why) orelse return error.NoEngine;
        errdefer base.drop(gpa, false);
        const exec = c.wasm_runtime_create_exec_env(base.inst, stack) orelse return error.NoEngine;
        errdefer c.wasm_runtime_destroy_exec_env(exec);
        return .{ .gpa = gpa, .io = io, .session = try .init(gpa, options), .lines = .init(gpa, .{}), .base = base, .env = exec };
    }

    pub fn deinit(p: *Prompt) void {
        c.wasm_runtime_destroy_exec_env(p.env);
        p.base.drop(p.gpa, false);
        p.session.deinit();
        p.lines.deinit();
        env.unregister();
        c.wasm_runtime_destroy();
    }

    /// Runs each statement that `text`, one line or several, completes.
    /// Whether one is still open.
    pub fn line(p: *Prompt, text: []const u8, out: *Writer) Error!bool {
        try p.lines.add(text);
        return p.rest(out);
    }

    fn rest(p: *Prompt, out: *Writer) Error!bool {
        while (true) switch (try p.lines.next()) {
            .statement => |read| {
                var tree = read;
                defer tree.deinit();
                // Those after one that went wrong were typed for what it was
                // to do.
                if (!try p.run(tree.source, out)) {
                    p.lines.clear();
                    return false;
                }
            },
            .unfinished => return true,
            .nothing => return false,
        };
    }

    /// No more lines come.
    pub fn end(p: *Prompt, out: *Writer) Error!void {
        p.lines.end();
        _ = try p.rest(out);
    }

    /// Gives up the statement that is open.
    pub fn clear(p: *Prompt) void {
        p.lines.clear();
    }

    /// One statement, or several as one; whether all went well.
    pub fn run(p: *Prompt, text: []const u8, out: *Writer) Error!bool {
        if (!wamr.enter()) return error.NoEngine;
        const module = switch (try p.session.add(text)) {
            .module => |m| m,
            .problems => |all| {
                for (all) |x| try p.problem(x, text, out);
                return false;
            },
        };
        var why: [160]u8 = undefined;
        const l = try load(p.gpa, module.wasm, p.base.inst, p.env, &why) orelse {
            try p.session.stopped();
            try out.print("Not run: {s}\n", .{std.mem.sliceTo(&why, 0)});
            return false;
        };
        defer l.drop(p.gpa, true);
        const memory = env.memory(p.base.inst);
        for (module.data) |d| @memcpy(memory[d.at..][0..d.bytes.len], d.bytes);
        c.wasm_runtime_set_module_inst(p.env, l.inst);
        defer c.wasm_runtime_set_module_inst(p.env, p.base.inst);

        var call: env.Call = .{ .io = p.io, .out = out };
        const outer = env.current;
        env.current = &call;
        defer env.current = outer;
        const f = c.wasm_runtime_lookup_function(l.inst, "run").?;
        const fine = c.wasm_runtime_call_wasm(p.env, f, 0, null);
        if (call.failed) return error.WriteFailed;
        if (!fine) {
            // Else the next statement, on the same environment, would stop too.
            defer c.wasm_runtime_clear_exception(l.inst);
            try p.session.stopped();
            if (!call.aborted) {
                const said = c.wasm_runtime_get_exception(l.inst);
                try env.stopped(if (said == null) "" else std.mem.span(@as([*:0]const u8, @ptrCast(said))), out);
            }
            return false;
        }
        if (module.value) {
            try p.session.show(env.memory(p.base.inst), out);
            try out.writeByte('\n');
        }
        return true;
    }

    /// `parent`: whose memory it shares, `exec` its; null: it has its own.
    fn load(gpa: Allocator, wasm: []const u8, parent: c.wasm_module_inst_t, exec: c.wasm_exec_env_t, why: *[160]u8) Allocator.Error!?Loaded {
        // WAMR keeps the bytes, and writes in them.
        var l: Loaded = .{ .bytes = try gpa.dupe(u8, wasm) };
        l.module = c.wasm_runtime_load(l.bytes.ptr, @intCast(l.bytes.len), why, why.len);
        if (l.module != null) l.inst = wasm_runtime_instantiate_internal(l.module, parent, exec, stack, 0, 0, why, why.len);
        if (l.inst != null) return l;
        l.drop(gpa, parent != null);
        return null;
    }

    /// A problem, under the line it is in.
    fn problem(p: *Prompt, x: castle.Problem, refused: []const u8, out: *Writer) Error!void {
        var name_buf: [24]u8 = undefined;
        const its_name = std.fmt.bufPrint(&name_buf, "{d}.ts", .{p.session.entries.items.len + 1}) catch unreachable;
        const is_new = std.mem.eql(u8, x.file, its_name);
        const source = if (is_new) refused else p.session.entry(x.file) orelse {
            return out.print("{f} ({s})\n", .{ x, x.file });
        };
        // What is missing at the end is so after the last of the text.
        const at = @min(x.at.start, std.mem.trimEnd(u8, source, " \t\r\n").len);
        const start = if (std.mem.lastIndexOfScalar(u8, source[0..at], '\n')) |i| i + 1 else 0;
        const stop = std.mem.indexOfScalarPos(u8, source, at, '\n') orelse source.len;
        const shown = std.mem.trimEnd(u8, source[start..stop], "\r");
        if (!is_new) try out.writeAll("In what was typed before:\n");
        try out.print("  {s}\n  ", .{shown});
        for (source[start..at]) |b| if (b == '\t') try out.writeByte('\t') else if (b & 0xc0 != 0x80) try out.writeByte(' ');
        const to = @min(@max(x.at.end, at + 1), @max(stop, at + 1));
        for (at..to) |i| if (i >= source.len or source[i] & 0xc0 != 0x80) try out.writeByte('^');
        try out.print("\n{f}\n", .{x});
    }
};

// WAMR's own (wasm_runtime_common.h, 2.4.6), not in its API: how it makes
// an instance for another thread, which shares its parent's memory. To be
// looked at again when WAMR's version changes.
extern fn wasm_runtime_instantiate_internal(module: c.wasm_module_t, parent: c.wasm_module_inst_t, env: c.wasm_exec_env_t, stack_size: u32, heap_size: u32, max_pages: u32, why: [*]u8, why_len: u32) c.wasm_module_inst_t;
extern fn wasm_runtime_deinstantiate_internal(inst: c.wasm_module_inst_t, shares: bool) void;
