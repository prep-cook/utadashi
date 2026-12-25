//! A select list: a control that shows the choice and opens the others.

const std = @import("std");
const theme = @import("theme.zig");
const popup = @import("popup.zig");
const scroll = @import("scroll.zig");
const frame = @import("frame.zig");
const Frame = frame.Frame;

pub const Options = struct { name: []const u8, state: frame.State = .live };

pub const list_width = theme.control_column + 2 * theme.s1;

pub const Select = struct {
    open: bool = false,
    marked: usize = 0,
    /// The choice that the mark has followed: another one from outside takes the mark with it.
    seen: usize = 0,
    /// Moves a list that scrolls to the marked row.
    reveal: bool = true,

    /// Whether `chosen` changed.
    pub fn show(self: *Select, f: Frame, items: []const []const u8, chosen: *usize, options: Options) bool {
        // What follows on the page keeps its identity when the popup comes and goes.
        _ = f.c.open(.{}, null);
        defer f.c.end();
        const it = opener(f, items[chosen.*], options);
        const before = chosen.*;
        if (!self.open) {
            if (it.clicked or f.key(it) == .down) {
                f.takeKey();
                self.* = .{ .open = true, .marked = before, .seen = before };
            }
            return false;
        }
        if (before != self.seen) self.* = .{ .open = true, .marked = before, .seen = before };
        // The list may have become shorter.
        self.marked = @min(self.marked, items.len - 1);
        // The keyboard stays with the control, so a click on it here is Enter or Space.
        if (it.clicked) self.choose(f, chosen, self.marked);
        if (f.key(it)) |key| {
            switch (key) {
                .up => self.marked -|= 1,
                .down => self.marked = @min(self.marked + 1, items.len - 1),
                .escape => self.open = false,
                else => {},
            }
            self.reveal = true;
            f.takeKey();
        }
        if (popup.clickedOutside(f) or !it.focused) self.open = false;
        if (!self.open) {
            f.c.changed = true;
            return chosen.* != before;
        }
        popup.open(f, .{ .box = it.rect, .left = it.rect.x - theme.s1 }, list_width, listHeight(items.len));
        defer f.c.end();
        if (list(f, options.name, items, chosen.*, &self.marked, self.reveal)) |index| self.choose(f, chosen, index);
        self.reveal = false;
        return chosen.* != before;
    }

    /// The same for a list of names. The one that was picked. Nothing can be while `chosen` is
    /// not among them.
    pub fn named(self: *Select, f: Frame, names: []const []const u8, chosen: []const u8, options: Options) ?[]const u8 {
        var index = for (names, 0..) |name, i| {
            if (std.mem.eql(u8, name, chosen)) break i;
        } else {
            _ = opener(f, "", .{ .name = options.name, .state = .disabled });
            return null;
        };
        return if (self.show(f, names, &index, options)) names[index] else null;
    }

    fn choose(self: *Select, f: Frame, chosen: *usize, index: usize) void {
        chosen.* = index;
        self.open = false;
        f.c.changed = true;
    }
};

pub fn listHeight(count: usize) f32 {
    return @as(f32, @floatFromInt(count)) * theme.control_height + 2 * theme.s1;
}

/// The choices inside an open popup of the control `name`, which scrolls when they are too
/// many. The one that was pressed.
pub fn list(f: Frame, name: []const u8, items: []const []const u8, chosen: usize, marked: *usize, reveal: bool) ?usize {
    _ = f.c.open(.{ .padding = .all(theme.s1), .width = .fill, .height = .fill }, null);
    defer f.c.end();
    const index = f.c.open(.{ .width = .fill, .height = .fill, .scroll = true, .scrollbar = .{ .overlay = f.colors.track_off } }, null);
    defer f.c.end();
    f.c.addA11y(index, .listbox, name, "", false, true);
    // As many rows as a popup of the window's height shows: a shorter list never moves.
    if (reveal) scroll.reveal(f, index, marked.*, theme.control_height, (f.c.size.h - theme.s4) / theme.control_height);
    var pressed: ?usize = null;
    for (items, 0..) |item, i| {
        const it = option(f, item, theme.control_column, theme.control_height, i == marked.*, i == chosen);
        if (it.hovered) marked.* = i;
        if (it.clicked) pressed = i;
    }
    return pressed;
}

/// One row of a list: its text, and a check on the one that is chosen.
pub fn option(f: Frame, label: []const u8, width: f32, height: f32, marked: bool, chosen: bool) frame.Look {
    const index = f.c.open(.{ .direction = .row, .align_items = .center, .gap = theme.s2, .width = .fill, .height = .{ .px = height }, .padding = .{ .left = theme.s3, .right = theme.s2 }, .radius = theme.radius, .corner_circular = true, .control = true }, null);
    defer f.c.end();
    const it = f.look(index, .live, false);
    f.c.addA11y(index, .option, label, "", chosen, true);
    if (marked) f.current().background = f.colors.accent_tint;
    f.text(label, .{ .width = width - theme.s3 - 2 * theme.s2 - theme.icon });
    if (chosen) f.icon(.check, f.colors.accent);
    return it;
}

/// The control that shows the choice and opens a popup.
pub fn opener(f: Frame, label: []const u8, options: Options) frame.Look {
    const width = theme.control_column;
    const it = f.control(.{ .width = .{ .px = width }, .height = .{ .px = theme.control_height } }, options.state, true);
    defer f.c.end();
    f.c.addA11y(f.openIndex(), .menu_button, options.name, label, false, options.state != .disabled);
    f.face(it);
    {
        _ = f.c.open(.{ .direction = .row, .align_items = .center, .width = .fill, .height = .fill, .gap = theme.s2, .padding = .{ .left = theme.s3, .right = theme.s2 } }, null);
        defer f.c.end();
        f.text(label, .{ .width = width - theme.s3 - 2 * theme.s2 - theme.icon });
        f.icon(.expand, f.colors.text_dim);
    }
    if (it.ringed) f.ring(theme.radius, theme.focus_gap);
    return it;
}
