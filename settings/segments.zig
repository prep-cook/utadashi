//! A segmented switch: one of a few choices, all in view.

const theme = @import("theme.zig");
const icons = @import("icons.zig");
const Frame = @import("frame.zig").Frame;
const State = @import("frame.zig").State;

pub const Item = struct { text: []const u8, icon: ?icons.Name = null };
pub const Options = struct { name: []const u8, width: f32 = theme.control_column, state: State = .live };

/// The switch between the pages of the settings window.
pub fn pageSwitch(f: Frame, selected: *usize, name: []const u8) bool {
    const pages = [_]Item{
        .{ .text = f.string(.appearance), .icon = .look },
        .{ .text = f.string(.lyrics), .icon = .lyrics },
        .{ .text = f.string(.panel), .icon = .panel },
        .{ .text = f.string(.general), .icon = .general },
    };
    return segments(f, &pages, selected, .{ .name = name, .width = pages.len * theme.page_cell + 2 * theme.knob_inset });
}

/// Whether `selected` changed. One stop for Tab; the arrow keys choose.
pub fn segments(f: Frame, items: []const Item, selected: *usize, options: Options) bool {
    const before = selected.*;
    const it = f.control(.{
        .direction = .row,
        .width = .{ .px = options.width },
        .height = .{ .px = theme.control_height },
        .padding = .all(theme.knob_inset),
    }, options.state, true);
    defer f.c.end();
    f.c.addA11y(f.openIndex(), .group, options.name, items[before].text, false, options.state != .disabled);
    f.surface(theme.radius, f.colors.trough, f.colors.line, null);
    if (f.key(it)) |key| {
        const next = switch (key) {
            .left => before -| 1,
            .right => @min(before + 1, items.len - 1),
            else => null,
        };
        if (next) |index| {
            selected.* = index;
            f.takeKey();
        }
    }
    const width = (options.width - 2 * theme.knob_inset) / @as(f32, @floatFromInt(items.len));
    for (items, 0..) |item, i| {
        // The catalogue holds the second one still, or all when it is off or has the focus.
        const state: State = switch (options.state) {
            .hover, .pressed => |held| if (i == 1) held else .focus,
            else => |all| all,
        };
        if (segment(f, item, width, i == selected.*, it.ringed, state)) {
            selected.* = i;
            f.c.focusId(it.id);
            f.c.changed = true;
        }
    }
    return selected.* != before;
}

fn segment(f: Frame, item: Item, width: f32, selected: bool, ringed: bool, state: State) bool {
    const height = theme.control_height - 2 * theme.knob_inset;
    const index = f.c.open(.{ .direction = .row, .align_items = .center, .justify = .center, .gap = theme.s2, .width = .{ .px = width }, .height = .{ .px = height }, .radius = theme.radius_small, .corner_circular = true, .control = true }, null);
    defer f.c.end();
    const it = f.look(index, state, false);
    f.c.addA11y(index, .tab, item.text, "", selected, state != .disabled);
    const style = f.current();
    if (selected) {
        style.background = f.colors.thumb;
        style.shadow = f.raised();
    } else if (it.pressed) style.background = f.colors.hover;
    if (item.icon) |name| f.icon(name, if (selected) f.colors.accent else f.colors.text_dim);
    const taken: f32 = if (item.icon != null) theme.icon + theme.s2 else 0;
    const room = width - 2 * theme.s1 - taken;
    const natural = f.textWidth(item.text, .{ .medium = selected });
    f.text(item.text, .{ .dim = !(selected or it.hovered or it.pressed), .medium = selected, .width = @min(natural, room) });
    if (ringed and selected) f.ring(theme.radius_small, 0);
    return it.clicked;
}
