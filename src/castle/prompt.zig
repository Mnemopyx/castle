//! AssemblyScript a line at a time: each statement compiled (`Session`) and
//! run by Wasmtime when its last line is there, its value and what it says to
//! the host written as text.
//!
//!     var p: Prompt = try .init(gpa, io, .{});
//!     defer p.deinit();
//!     const more = try p.line("let x = 2;\n", out); // it wants more lines
//!
//! One thread's at a time.

const std = @import("std");
const Allocator = std.mem.Allocator;
const as = @import("assemblyscript");
const castle = @import("castle");
const wasmtime = @import("wasmtime.zig");
const Linker = wasmtime.Linker;
const Store = wasmtime.Store;
const env = @import("env.zig");
const Session = castle.Session;
const Writer = std.Io.Writer;

pub const Prompt = struct {
    gpa: Allocator,
    io: std.Io,
    session: Session,
    lines: as.Lines,
    linker: *Linker,
    /// Whose memory all statements share. Each is an instance there, some
    /// KB that stay until it goes.
    store: *Store,

    pub const Error = Allocator.Error || Writer.Error || error{NoEngine};

    pub fn init(gpa: Allocator, io: std.Io, options: Session.Options) Error!Prompt {
        // A statement runs once, as a rule: that it is compiled soon counts.
        const linker: *Linker = try .init(gpa, .quick, &.{env.natives});
        errdefer linker.deinit();
        const store: *Store = try .init(gpa, linker);
        errdefer store.deinit();
        try store.provide(Session.memory[0], Session.memory[1], Session.heap >> 16);
        return .{ .gpa = gpa, .io = io, .session = try .init(gpa, options), .lines = .init(gpa, .{}), .linker = linker, .store = store };
    }

    pub fn deinit(p: *Prompt) void {
        p.store.deinit();
        p.linker.deinit();
        p.session.deinit();
        p.lines.deinit();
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
        const module = switch (try p.session.add(text)) {
            .module => |m| m,
            .problems => |all| {
                for (all) |x| try p.problem(x, text, out);
                return false;
            },
        };
        const memory = p.store.memory();
        for (module.data) |d| @memcpy(memory[d.at..][0..d.bytes.len], d.bytes);
        var call: env.Call = .{ .io = p.io, .out = out };
        const outer = env.current;
        env.current = &call;
        defer env.current = outer;
        var why: wasmtime.Why = .{};
        const loaded = wasmtime.Module.load(module.wasm, .quick, &why) orelse {
            try p.session.stopped();
            try out.print("Not run: {s}\n", .{why.told()});
            return false;
        };
        defer loaded.deinit();
        const x = p.store;
        const fine = x.instantiate(loaded) and x.call(x.function("run", "()").?, &.{});
        if (call.failed) return error.WriteFailed;
        if (!fine) {
            try p.session.stopped();
            if (!call.aborted) try env.stopped(x.why(), out);
            return false;
        }
        if (module.value) {
            try p.session.show(p.store.memory(), out);
            try out.writeByte('\n');
        }
        return true;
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

