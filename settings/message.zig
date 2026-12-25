//! What stands in the place of the results: a search in progress, nothing found, or no
//! connection. And in the place of a whole window: the program it belongs to does not run, or no
//! song plays.

const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const strings = @import("strings.zig");
const button = @import("button.zig");
const Frame = @import("frame.zig").Frame;

pub const Kind = enum { searching, not_found, offline, not_running, nothing_plays };

/// Whether "Try again" was pressed, which only `offline` has.
pub fn message(f: Frame, kind: Kind) bool {
    const icon: icons.Name, const title: strings.Key, const hint: ?strings.Key = switch (kind) {
        .searching => .{ .busy, .searching, null },
        .not_found => .{ .not_found, .not_found, .not_found_hint },
        .offline => .{ .offline, .offline, .offline_hint },
        .not_running => .{ .not_found, .not_running, .not_running_hint },
        .nothing_plays => .{ .lyrics, .nothing_plays, .nothing_plays_hint },
    };
    const index = f.c.open(.{ .align_items = .center, .gap = theme.s3 }, null);
    defer f.c.end();
    f.c.addA11y(index, .group, f.string(title), "", false, true);
    const turns = kind == .searching and !f.c.reduced_motion;
    _ = f.c.open(.{ .width = .{ .px = theme.icon_large }, .height = .{ .px = theme.icon_large }, .spin = if (turns) theme.busy_spin else 0 }, null);
    ui.icon(f.c, icons.large(icon), .{ .size = theme.icon_large * theme.icon_scale, .frame = theme.icon_large, .color = f.colors.text_dim });
    f.c.end();
    {
        _ = f.c.open(.{ .align_items = .center, .gap = theme.s1 }, null);
        defer f.c.end();
        f.text(f.string(title), .{ .medium = true });
        if (hint) |key| f.text(f.string(key), .{ .dim = true });
    }
    return kind == .offline and button.button(f, f.string(.retry), .{ .icon = .retry });
}

/// The message in the middle of the room that is left. Whether "Try again" was pressed.
pub fn centered(f: Frame, kind: Kind) bool {
    _ = f.c.open(.{ .width = .fill, .grow = 1, .align_items = .center, .justify = .center }, null);
    defer f.c.end();
    return message(f, kind);
}
