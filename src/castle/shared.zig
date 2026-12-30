//! Type information that Zig and scripts share: gom4z's (`typeinfo.zig`
//! there) in pages that Zig writes through a mapping of its own, and that
//! each script which asks for them has as a memory beside its own
//! ("castle" "types"), mapped so that it can only be read. A store into it
//! ends the script's call with an error, and nothing else.
//!
//! But `memory.fill` and `memory.copy` into it end the whole program:
//! Wasmtime does those outside what it recovers from. Castle writes neither
//! for this memory, nor a store. A module that Castle did not make has to be
//! looked through for them before it is given these pages.
//!
//! The memories of an engine come from one maker, so programs that ask have
//! an engine of their own (`wasmtime.Compiler.types`), and what they have of
//! memory is made here too.

const std = @import("std");
const builtin = @import("builtin");
const typeinfo = @import("gom4z").typeinfo;
const c = @import("wasmtime");
const windows = builtin.os.tag == .windows;

/// What scripts see from the start; only what is used takes memory.
pub const pages = @import("castle").types_pages;
pub const size = pages << 16;
/// By what module and name a program imports it.
pub const from = @import("castle").types_memory;
/// For how many types.
const room = 1 << 16;

/// What Wasmtime is told to set aside for a memory, and past it.
const reservation = 4 << 30;
const guard = 32 << 20;
const whole = reservation + guard;

const os = if (windows) struct {
    extern "kernel32" fn CreateFileMappingW(?*anyopaque, ?*anyopaque, u32, u32, u32, ?*anyopaque) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn MapViewOfFile(?*anyopaque, u32, u32, u32, usize) callconv(.winapi) ?[*]align(4096) u8;
    extern "kernel32" fn UnmapViewOfFile(?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn CloseHandle(?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn VirtualAlloc(?*anyopaque, usize, u32, u32) callconv(.winapi) ?[*]align(4096) u8;
    extern "kernel32" fn VirtualFree(?*anyopaque, usize, u32) callconv(.winapi) i32;
} else struct {
    extern "c" fn memfd_create([*:0]const u8, c_uint) c_int;
    extern "c" fn shm_open([*:0]const u8, c_int, ...) c_int;
    extern "c" fn shm_unlink([*:0]const u8) c_int;
    extern "c" fn getpid() c_int;
    extern "c" fn close(c_int) c_int;
    extern "c" fn ftruncate(c_int, i64) c_int;
    extern "c" fn mmap(?*anyopaque, usize, c_int, c_int, c_int, i64) ?*anyopaque;
    extern "c" fn mprotect(?*anyopaque, usize, c_int) c_int;
    extern "c" fn munmap(?*anyopaque, usize) c_int;

    const shared = 1;
    const fixed = 0x10;
    /// Private, of no file, and no swap set aside for it.
    const reserve: c_int = if (builtin.os.tag == .linux) 0x02 | 0x20 | 0x4000 else 0x02 | 0x1000 | 0x40;
    fn map(at: ?*anyopaque, n: usize, access: c_int, flags: c_int, fd: c_int) ?[*]align(4096) u8 {
        const p = mmap(at, n, access, flags, fd, 0);
        return if (@intFromPtr(p) == std.math.maxInt(usize)) null else @ptrCast(@alignCast(p));
    }
    /// Memory that has no name, to be mapped more than once.
    fn unnamed() c_int {
        if (builtin.os.tag == .linux) return memfd_create("types", 1);
        var buf: [40]u8 = undefined;
        const name = std.fmt.bufPrintSentinel(&buf, "/castle.{d}.{d}", .{ getpid(), made.fetchAdd(1, .monotonic) }, 0) catch unreachable;
        const fd = shm_open(name, 0x0002 | 0x0200 | 0x0800, @as(c_uint, 0o600)); // RDWR, CREAT, EXCL: macOS's
        _ = shm_unlink(name);
        return fd;
    }
    var made: std.atomic.Value(u32) = .init(0);
};

pub const Types = struct {
    handle: if (windows) ?*anyopaque else c_int,
    /// What Zig writes in: `arena.sync`.
    arena: typeinfo.Arena,

    pub fn init() error{NoEngine}!Types {
        // The file is empty: all 0.
        const handle = if (windows)
            // Set aside, and here for every view once it is for one.
            os.CreateFileMappingW(@ptrFromInt(std.math.maxInt(usize)), null, 0x04 | 0x4000000, whole >> 32, whole & 0xffffffff, null) orelse return error.NoEngine
        else blk: {
            const fd = os.unnamed();
            if (fd < 0) return error.NoEngine;
            break :blk fd;
        };
        errdefer _ = if (windows) os.CloseHandle(handle) else os.close(handle);
        const mine = if (windows) blk: {
            const p = os.MapViewOfFile(handle, 2, 0, 0, size) orelse return error.NoEngine;
            errdefer _ = os.UnmapViewOfFile(p);
            break :blk os.VirtualAlloc(p, size, 0x1000, 0x04) orelse return error.NoEngine;
        } else blk: {
            if (os.ftruncate(handle, size) != 0) return error.NoEngine;
            break :blk os.map(null, size, 3, os.shared, handle) orelse return error.NoEngine;
        };
        return .{ .handle = handle, .arena = typeinfo.Arena.init(mine[0..size], room) catch unreachable };
    }
    /// Scripts that have it keep it.
    pub fn deinit(t: *Types) void {
        if (windows) {
            _ = os.UnmapViewOfFile(t.arena.bytes.ptr);
            _ = os.CloseHandle(t.handle);
        } else {
            _ = os.munmap(t.arena.bytes.ptr, size);
            _ = os.close(t.handle);
        }
    }

    /// As large as a memory, and to be read only.
    fn view(t: *const Types) ?[*]align(4096) u8 {
        if (windows) return os.MapViewOfFile(t.handle, 4, 0, 0, whole);
        const p = os.map(null, whole, 0, os.reserve, -1) orelse return null;
        if (os.map(p, size, 1, os.shared | os.fixed, t.handle) != null) return p;
        _ = os.munmap(p, whole);
        return null;
    }

    /// It as a memory of `cx`'s, whose engine is `configure`d.
    pub fn memory(t: *const Types, cx: *c.wasmtime_context_t) error{NoEngine}!c.wasmtime_memory_t {
        var ty: ?*c.wasm_memorytype_t = null;
        if (c.wasmtime_memorytype_new(pages, true, pages, false, false, 16, &ty)) |e| {
            c.wasmtime_error_delete(e);
            return error.NoEngine;
        }
        defer c.wasm_memorytype_delete(ty);
        making = t;
        defer making = null;
        var m: c.wasmtime_memory_t = undefined;
        if (c.wasmtime_memory_new(cx, ty, &m)) |e| {
            c.wasmtime_error_delete(e);
            return error.NoEngine;
        }
        return m;
    }
};

/// The memory being made is these; null: a script's own.
threadlocal var making: ?*const Types = null;

pub fn configure(g: *c.wasm_config_t) void {
    var maker: c.wasmtime_memory_creator_t = .{ .env = null, .new_memory = &Memory.new, .finalizer = null };
    c.wasmtime_config_host_memory_creator_set(g, &maker);
    c.wasmtime_config_wasm_multi_memory_set(g, true);
    c.wasmtime_config_memory_reservation_set(g, reservation);
    c.wasmtime_config_memory_guard_size_set(g, guard);
}

const Memory = struct {
    p: [*]align(4096) u8,
    len: usize,
    whole: usize,
    types: bool,

    const gpa = std.heap.c_allocator;

    fn new(_: ?*anyopaque, r: [*c]const c.wasmtime_memory_request_t, out: [*c]c.wasmtime_linear_memory_t) callconv(.c) ?*c.wasmtime_error_t {
        const n = r.*.reserved_size_in_bytes + r.*.guard_size_in_bytes;
        const m = gpa.create(Memory) catch return c.wasmtime_error_new("no memory");
        m.* = .{ .p = undefined, .len = 0, .whole = n, .types = making != null };
        const got = if (making) |t| blk: {
            m.len = size;
            break :blk if (n <= whole) t.view() else null;
        } else if (windows)
            os.VirtualAlloc(null, n, 0x2000, 0x01)
        else
            os.map(null, n, 0, os.reserve, -1);
        m.p = got orelse {
            gpa.destroy(m);
            return c.wasmtime_error_new("no memory");
        };
        if (!m.types and !m.larger(r.*.minimum)) {
            drop(m);
            return c.wasmtime_error_new("no memory");
        }
        out.* = .{ .env = m, .get_memory = &get, .grow_memory = &grow, .finalizer = &drop };
        return null;
    }
    fn larger(m: *Memory, n: usize) bool {
        if (n > 0 and !(if (windows) os.VirtualAlloc(m.p, n, 0x1000, 0x04) != null else os.mprotect(m.p, n, 3) == 0)) return false;
        m.len = n;
        return true;
    }
    fn get(e: ?*anyopaque, n: [*c]usize, most: [*c]usize) callconv(.c) [*c]u8 {
        const m: *Memory = @ptrCast(@alignCast(e));
        n.* = m.len;
        most.* = m.whole - guard;
        return m.p;
    }
    fn grow(e: ?*anyopaque, n: usize) callconv(.c) ?*c.wasmtime_error_t {
        const m: *Memory = @ptrCast(@alignCast(e));
        return if (!m.types and m.larger(n)) null else c.wasmtime_error_new("no memory");
    }
    fn drop(e: ?*anyopaque) callconv(.c) void {
        const m: *Memory = @ptrCast(@alignCast(e));
        if (windows) {
            _ = if (m.types) os.UnmapViewOfFile(m.p) else os.VirtualFree(m.p, 0, 0x8000);
        } else _ = os.munmap(m.p, if (m.types) whole else m.whole);
        gpa.destroy(m);
    }
};
