//! The module table. `build.zig` wires the program from it, so a module can only
//! import what its row lists, and `check.zig` covers what the compiler does not.

pub const Module = struct {
    name: []const u8,
    imports: []const []const u8 = &.{},
    /// pkg-config names. A module with libraries has a `c.h` that becomes `@import("c")`.
    libraries: []const []const u8 = &.{},
    /// A single file at `src/<name>.zig` instead of `src/<name>/<name>.zig`.
    single_file: bool = false,
};

pub const all = [_]Module{
    .{ .name = "types", .single_file = true },
    .{ .name = "text", .single_file = true },
    .{ .name = "hanzi", .single_file = true },
    .{ .name = "menu", .imports = &.{"text"}, .single_file = true },
    .{ .name = "preferences", .imports = &.{ "types", "text" }, .single_file = true },
    .{ .name = "timeline", .imports = &.{"types"}, .single_file = true },
    .{ .name = "session", .imports = &.{ "types", "timeline" } },
    .{ .name = "lyrics", .imports = &.{ "types", "hanzi" }, .libraries = &.{ "expat", "opencc" } },
    .{ .name = "bus", .libraries = &.{"dbus-1"} },
    .{ .name = "player", .imports = &.{ "types", "bus", "hanzi" } },
    .{ .name = "control", .imports = &.{ "types", "text", "menu", "bus" } },
    .{ .name = "source", .imports = &.{ "types", "lyrics" }, .libraries = &.{"libcurl"} },
    .{ .name = "store", .imports = &.{ "types", "preferences" }, .libraries = &.{"sqlite3"} },
    .{ .name = "worker", .imports = &.{ "types", "preferences", "lyrics", "source", "store" } },
    .{ .name = "paint", .imports = &.{"types"}, .libraries = &.{ "pangocairo", "freetype2" } },
    .{ .name = "overlay", .imports = &.{"types"}, .libraries = &.{"wayland-client"} },
    .{ .name = "link", .imports = &.{ "types", "preferences" } },
    .{ .name = "windows", .imports = &.{ "types", "preferences", "session", "worker", "link" } },
    .{ .name = "startup", .imports = &.{ "types", "preferences", "bus", "store", "worker" }, .single_file = true },
    .{ .name = "scene", .imports = &.{ "types", "text", "menu", "session", "paint", "overlay" } },
};

/// The second program, in `settings/` beside `src/`. No module imports it.
pub const settings: Module = .{ .name = "settings", .imports = &.{ "nanoui", "types", "text", "preferences", "paint", "link" }, .libraries = &.{"fontconfig"} };

pub fn find(name: []const u8) ?Module {
    if (std.mem.eql(u8, settings.name, name)) return settings;
    for (all) |module| {
        if (std.mem.eql(u8, module.name, name)) return module;
    }
    return null;
}

const std = @import("std");
