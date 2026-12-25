//! Where `castle` keeps what is the user's: its history, and the copies of
//! asc's library that editors show.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const is_windows = builtin.os.tag == .windows;

pub const Which = enum { data, cache };

/// The path of `file` there. error.NoHome: the variables it is found from
/// are unset.
pub fn file(a: Allocator, env: *const std.process.Environ.Map, which: Which, name: []const u8) ![]const u8 {
    const join = std.fs.path.join;
    if (is_windows) return join(a, &.{ env.get("LOCALAPPDATA") orelse return error.NoHome, "Castle", name });
    if (builtin.os.tag == .macos) return join(a, &.{ env.get("HOME") orelse return error.NoHome, "Library", if (which == .cache) "Caches" else "Application Support", "Castle", name });
    const variable, const under = switch (which) {
        .data => .{ "XDG_DATA_HOME", ".local/share" },
        .cache => .{ "XDG_CACHE_HOME", ".cache" },
    };
    if (env.get(variable)) |x| if (x.len > 0) return join(a, &.{ x, "castle", name });
    return join(a, &.{ env.get("HOME") orelse return error.NoHome, under, "castle", name });
}
