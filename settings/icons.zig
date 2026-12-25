//! The icons: Lucide 1.96.0 (LICENSES/ISC-Lucide.txt), on its grid of 24 by 24.

const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");

pub const Name = enum { look, lyrics, panel, general, search, song, person, close, up, down, expand, check, hash, minus, square, file, no_lyrics, not_found, busy, offline, retry, plus, rotate_ccw };

fn path(name: Name) []const u8 {
    return switch (name) {
        .look => "M12 22a7 7 0 0 0 7-7c0-2-1-3.9-3-5.5s-3.5-4-4-6.5c-.5 2.5-2 4.9-4 6.5S5 13 5 15a7 7 0 0 0 7 7",
        .lyrics => "M16 5H3M11 12H3M11 19H3M21 16V5M15 16a3 3 0 1 0 6 0a3 3 0 1 0 -6 0",
        .panel => "M4 6h16a2 2 0 0 1 2 2v8a2 2 0 0 1 -2 2h-16a2 2 0 0 1 -2 -2v-8a2 2 0 0 1 2 -2",
        .general => "M14 17H5M19 7h-9M14 17a3 3 0 1 0 6 0a3 3 0 1 0 -6 0M4 7a3 3 0 1 0 6 0a3 3 0 1 0 -6 0",
        .search => "M21 21l-4.34-4.34M3 11a8 8 0 1 0 16 0a8 8 0 1 0 -16 0",
        .song => "M21 16V3a1 1 0 0 0-1.28-.96l-10 2.917a1 1 0 0 0-.72.96V19M15 16a3 3 0 1 0 6 0a3 3 0 1 0 -6 0M3 19a3 3 0 1 0 6 0a3 3 0 1 0 -6 0",
        .person => "M19 21v-2a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4v2M8 7a4 4 0 1 0 8 0a4 4 0 1 0 -8 0",
        .close => "M18 6 6 18M6 6l12 12",
        .up => "M5 12l7-7 7 7M12 19V5",
        .down => "M12 5v14M19 12l-7 7-7-7",
        .expand => "M7 15l5 5 5-5M7 9l5-5 5 5",
        .check => "M20 6 9 17l-5-5",
        .hash => "M4 9h16M4 15h16M10 3L8 21M16 3l-2 18",
        .minus => "M5 12h14",
        .square => "M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2",
        .file => "M11.65 22H18a2 2 0 0 0 2-2V8a2.4 2.4 0 0 0-.706-1.706l-3.588-3.588A2.4 2.4 0 0 0 14 2H6a2 2 0 0 0-2 2v10.35M14 2v5a1 1 0 0 0 1 1h5M8 20v-7l3 1.474M4 20a2 2 0 1 0 4 0a2 2 0 1 0 -4 0",
        .no_lyrics => "M16 5H3M11 12H3M16 19H3M15.5 9.5l5 5M20.5 9.5l-5 5",
        .not_found => "M2 12a10 10 0 1 0 20 0a10 10 0 1 0 -20 0M15 9l-6 6M9 9l6 6",
        .busy => "M21 12a9 9 0 1 1-6.219-8.56",
        .offline => "M12 20h.01M8.5 16.429a5 5 0 0 1 7 0M5 12.859a10 10 0 0 1 5.17-2.69M19 12.859a10 10 0 0 0-2.007-1.523M2 8.82a15 15 0 0 1 4.177-2.643M22 8.82a15 15 0 0 0-11.288-3.764M2 2l20 20",
        .retry => "M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8M21 3v5h-5",
        .plus => "M5 12h14M12 5v14",
        .rotate_ccw => "M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8M3 3v5h5",
    };
}

/// The names that nanoui knows an icon by. Its strokes are as thick at either size.
pub fn small(name: Name) []const u8 {
    return @tagName(name);
}

pub fn large(name: Name) []const u8 {
    return switch (name) {
        inline else => |tag| "large " ++ @tagName(tag),
    };
}

/// The icon in the place of a cover that is not there.
pub const no_cover = "no cover";

const names = std.enums.values(Name);
const sources = blk: {
    var all: [2 * names.len + 1]ui.IconSource = undefined;
    for (names, 0..) |name, i| {
        all[2 * i] = source(small(name), name, theme.icon_stroke);
        all[2 * i + 1] = source(large(name), name, theme.icon_stroke_large);
    }
    all[2 * names.len] = source(no_cover, .lyrics, theme.icon_stroke_cover);
    break :blk all;
};

fn source(comptime key: []const u8, comptime name: Name, comptime stroke: comptime_float) ui.IconSource {
    return .{ .name = key, .art = .{ .svg = std.fmt.comptimePrint(
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#000" stroke-width="{d}" stroke-linecap="round" stroke-linejoin="round"><path d="{s}"/></svg>
    , .{ stroke, path(name) }) } };
}

/// Call once, before the first window.
pub fn register() void {
    ui.registerIcons(&sources, .{});
}
