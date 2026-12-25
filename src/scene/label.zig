//! The label that names the button under the pointer.

const std = @import("std");
const types = @import("types");
const text = @import("text");
const overlay = @import("overlay");
const paint = @import("paint");
const places = @import("places.zig");

/// What it says of the button `which`: what that does now, and the quicker way where there is one.
fn wordsFor(language: text.Language, which: types.Button, locked: bool) [:0]const u8 {
    return text.get(language, switch (which) {
        .search => .menu_search,
        .lock => if (locked) .menu_unlock else .menu_lock,
        .smaller => .tip_smaller,
        .larger => .tip_larger,
        .earlier => .menu_earlier,
        .later => .menu_later,
        .settings => .menu_settings,
        .more => .tip_more,
        .quit => .menu_quit,
    });
}

pub const Label = struct {
    text: [:0]const u8,
    language: text.Language,
    dark: bool,
    /// Of the pane alone, and its corner on the panel's surface.
    size: types.Size,
    x: i32,
    y: i32,

    fn painted(self: Label) paint.Label {
        return .{ .text = self.text, .language = self.language.tag() };
    }

    /// Its surface, which has room for the shadow.
    pub fn spot(self: Label) overlay.LabelSpot {
        const place = self.painted().place(self.size);
        var hash: std.hash.Wyhash = .init(@intFromBool(self.dark));
        hash.update(self.language.tag());
        hash.update(self.text);
        return .{
            .size = place.surface,
            .x = self.x - @as(i32, @intCast(place.x)),
            .y = self.y - @as(i32, @intCast(place.y)),
            .look = hash.final(),
        };
    }

    pub fn draw(self: Label, canvas: types.Canvas) void {
        self.painted().draw(canvas, self.size, self.dark);
    }
};

/// Makes the labels. It keeps the size of the last text, which stays the same for every
/// picture of a line that is sung.
pub const Namer = struct {
    last: ?struct { text: [:0]const u8, language: text.Language, size: types.Size } = null,

    /// The label of the button lit in `panel`, whose parts are at `spots`, on an output of `area`.
    pub fn name(self: *Namer, panel: types.Panel, spots: paint.Spots, area: types.Size, language: text.Language, dark: bool) ?Label {
        const which = (panel.pointed orelse return null).button;
        const button = paint.buttons(panel, spots).get(which) orelse return null;
        const words = wordsFor(language, which, panel.locked);
        var label: Label = .{ .text = words, .language = language, .dark = dark, .size = undefined, .x = undefined, .y = undefined };
        const known = if (self.last) |last| last.text.ptr == words.ptr and last.language == language else false;
        if (!known) self.last = .{ .text = words, .language = language, .size = label.painted().size() };
        label.size = self.last.?.size;
        const at = paint.labelBeside(label.size, onOutput(button, spots.surface), onOutput(spots.bar, spots.surface), places.barUnder(spots), area);
        label.x = @round(at.x - spots.surface.x);
        label.y = @round(at.y - spots.surface.y);
        return label;
    }
};

fn onOutput(rect: paint.Rect, surface: paint.Rect) paint.Rect {
    return .{ .x = rect.x + surface.x, .y = rect.y + surface.y, .width = rect.width, .height = rect.height };
}
