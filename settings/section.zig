//! A group of settings: a title above a panel, and its rows.

const std = @import("std");
const preferences = @import("preferences");
const strings = @import("strings.zig");
const theme = @import("theme.zig");
const buttons = @import("button.zig");
const toggles = @import("toggle.zig");
const sliders = @import("slider.zig");
const ui = @import("nanoui").ui;
const Frame = @import("frame.zig").Frame;

pub const Section = struct {
    f: Frame,
    rows: usize = 0,

    /// `width` is the panel's, which reaches past the text on both sides.
    pub fn begin(f: Frame, title: []const u8, hint: ?[]const u8, width: f32) Section {
        const index = f.c.open(.{ .width = .{ .px = width }, .gap = theme.s2 }, null);
        f.c.addA11y(index, .group, title, "", false, true);
        {
            _ = f.c.open(.{ .direction = .row, .gap = theme.s3, .padding = .xy(theme.s3, 0) }, null);
            defer f.c.end();
            const room = width - 2 * theme.s3;
            const taken = @min(f.textWidth(title, .{ .medium = true }), room);
            f.text(title, .{ .medium = true, .width = taken });
            if (hint) |note| {
                // On the baseline of the title.
                _ = f.c.open(.{ .padding = .{ .top = theme.body.base - theme.small.base } }, null);
                defer f.c.end();
                f.text(note, .{ .type = theme.small, .dim = true, .width = @max(0, room - taken - theme.s3) });
            }
        }
        _ = f.c.open(.{ .width = .fill, .grow = 1, .padding = .xy(theme.s3, 0), .radius = theme.radius_large, .corner_circular = true, .background = f.colors.group }, null);
        return .{ .f = f };
    }

    pub fn end(self: *Section) void {
        self.f.c.end();
        self.f.c.end();
    }

    pub const Names = struct {
        label: []const u8,
        hint: ?[]const u8 = null,
        /// The place in an ordered list, from 1.
        place: ?usize = null,
    };

    /// Opens a row; its control follows, at the right edge. `endRow` closes it.
    pub fn row(self: *Section, names: Names) void {
        const f = self.f;
        if (self.rows > 0) _ = f.c.leaf(.{ .width = .fill, .height = .{ .px = theme.hairline }, .background = f.colors.line }, .none, null);
        self.rows += 1;
        // A source keeps its identity, and the keyboard with it, when it moves.
        if (names.place != null) ui.key(f.c, names.label);
        _ = f.c.open(.{ .direction = .row, .align_items = .center, .width = .fill, .min_height = theme.row, .padding = .xy(0, theme.s3 / 2) }, null);
        if (names.place) |place| f.text(f.c.print("{d}", .{place}), .{ .width = theme.s5, .dim = true });
        _ = f.c.open(.{ .grow = 1, .padding = .{ .right = theme.s4 } }, null);
        defer f.c.end();
        f.wrapped(names.label, .{});
        if (names.hint) |hint| f.wrapped(hint, .{ .type = theme.small, .dim = true });
    }

    pub fn endRow(self: *Section) void {
        self.f.c.end();
    }

    /// A row with a slider, which has its name.
    pub fn slider(self: *Section, hint: ?[]const u8, value: *i32, options: sliders.Options) sliders.Change {
        self.row(.{ .label = options.name, .hint = hint });
        defer self.endRow();
        return sliders.slider(self.f, value, options);
    }

    /// A row with a switch, and what it was switched to.
    pub fn toggle(self: *Section, names: Names, on: bool) ?bool {
        self.row(names);
        defer self.endRow();
        var switched = on;
        return if (toggles.toggle(self.f, &switched, names.label, .live)) switched else null;
    }

    /// A row with a button at its end. Whether it was pressed.
    pub fn button(self: *Section, names: Names, label: []const u8, options: buttons.Options) bool {
        self.row(names);
        defer self.endRow();
        return buttons.button(self.f, label, options);
    }

    /// A row that shifts the lyrics in time: later, how far, earlier and back to none.
    /// Whether `shift`, in milliseconds and positive for earlier, changed.
    pub fn timing(self: *Section, names: Names, shift: *i32) bool {
        self.row(names);
        defer self.endRow();
        const f = self.f;
        const limit = preferences.Settings.shift_limit;
        const step = preferences.Settings.shift_step;
        const before = shift.*;
        _ = f.c.open(.{ .direction = .row, .align_items = .center, .gap = theme.s1 }, null);
        defer f.c.end();
        const later_id = f.c.peekId(null);
        const later = buttons.iconButton(f, .minus, f.string(.shift_later), if (before > -limit) .live else .disabled);
        // As wide as the longest value, so that the buttons stay where they are.
        var room: f32 = 0;
        for ([_]i32{ -limit, 0, limit }) |end_value| room = @max(room, f.textWidth(shiftText(f, end_value), .{}));
        f.text(shiftText(f, before), .{ .width = @ceil(room), .alignment = .center });
        const earlier_id = f.c.peekId(null);
        const earlier = buttons.iconButton(f, .plus, f.string(.shift_earlier), if (before < limit) .live else .disabled);
        const reset_id = f.c.peekId(null);
        const reset = buttons.iconButton(f, .rotate_ccw, f.string(.shift_reset), if (before != 0) .live else .disabled);
        // The button that was used may now be off: the keyboard goes to one that is not.
        if (before <= -limit and f.c.focus == later_id) f.c.focusId(earlier_id);
        if (before >= limit and f.c.focus == earlier_id) f.c.focusId(later_id);
        if (before == 0 and f.c.focus == reset_id) f.c.focusId(later_id);
        if (later) shift.* = @max(before - step, -limit);
        if (earlier) shift.* = @min(before + step, limit);
        if (reset) shift.* = 0;
        return shift.* != before;
    }

    /// The lyric sources in their order: what each offers, and its switch. Whether `order` changed.
    pub fn sources(self: *Section, order: *preferences.Sources) bool {
        const before = order.*;
        for (before, 1..) |source, place| {
            const label: strings.Key, const hint: strings.Key = switch (source.provider) {
                .netease => .{ .netease, .word_timing },
                .kugou => .{ .kugou, .word_timing },
                .qqmusic => .{ .qqmusic, .word_timing },
                .lrclib => .{ .lrclib, .line_timing },
                // No online source, so it is not in the list.
                .local => unreachable,
            };
            const it = &order[place - 1];
            self.row(.{ .label = self.f.string(label), .hint = self.f.string(hint), .place = place });
            defer self.endRow();
            const moved = self.arrows(self.f.string(label), place, order.len);
            _ = toggles.toggle(self.f, &it.enabled, self.f.string(label), .live);
            switch (moved) {
                .none => {},
                .up => std.mem.swap(preferences.Source, it, &order[place - 2]),
                .down => std.mem.swap(preferences.Source, it, &order[place]),
            }
        }
        return !std.meta.eql(before, order.*);
    }

    fn arrows(self: *Section, label: []const u8, place: usize, count: usize) enum { none, up, down } {
        const f = self.f;
        _ = f.c.open(.{ .direction = .row, .align_items = .center, .gap = theme.s1, .padding = .{ .right = theme.s4 } }, null);
        defer f.c.end();
        const up_id = f.c.peekId(null);
        const up = buttons.iconButton(f, .up, f.c.print("{s} {s}", .{ label, f.string(.move_up) }), if (place > 1) .live else .disabled);
        const down_id = f.c.peekId(null);
        const down = buttons.iconButton(f, .down, f.c.print("{s} {s}", .{ label, f.string(.move_down) }), if (place < count) .live else .disabled);
        // At an end of the list the button that was used is off: the keyboard goes to the other one.
        if (place == 1 and f.c.focus == up_id) f.c.focusId(down_id);
        if (place == count and f.c.focus == down_id) f.c.focusId(up_id);
        return if (up) .up else if (down) .down else .none;
    }
};

/// How far `shift` ms moves the lyrics, in words.
fn shiftText(f: Frame, shift: i32) []const u8 {
    if (shift == 0) return f.string(.unshifted);
    const before, const after = std.mem.cut(u8, f.string(if (shift > 0) .shifted_earlier else .shifted_later), "{d}").?;
    const size = @abs(shift);
    const tenth = theme.second / theme.decimal;
    return f.c.print("{s}{d}.{d}{s}", .{ before, size / theme.second, size % theme.second / tenth, after });
}
