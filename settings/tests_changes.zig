//! What the components do when something changes under them: a composition that is given up, a
//! value from outside, a list that reorders, Tab out of a popup, too little room.

const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const preferences = @import("preferences");
const theme = @import("theme.zig");
const popup = @import("popup.zig");
const results = @import("results.zig");
const Select = @import("select.zig").Select;
const FontSelect = @import("fonts.zig").FontSelect;
const Section = @import("section.zig").Section;
const Frame = @import("frame.zig").Frame;
const tests = @import("tests.zig");
const Bench = tests.Bench;
const Typing = tests.Typing;
const Fonts = tests.Fonts;
const Coloring = tests.Coloring;
const Sliding = tests.Sliding;
const Listing = tests.Listing;

fn compose(t: *ui.Tester, str: []const u8) void {
    t.textOps(&.{.{ .set_marked = .{ .text = str, .sel_start = str.len, .sel_len = 0 } }});
}

test "a composition that is cleared or replaced is gone" {
    var b: Bench(Fonts, Fonts.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter });
    b.tester.settle(0.2);
    compose(&b.tester, "nihao");
    // The clear button, at the right end of the search field.
    const field = b.tester.findText("nihao").?;
    b.tester.click(16 + theme.s1 + theme.font_list - 16, field.y + field.h / 2);
    b.tester.settle(0.2);
    try testing.expectEqualStrings("", b.shown.select.list.search.buffer.text());
    try testing.expect(b.tester.hasText("WenKai"));
    compose(&b.tester, "nihao");
    b.shown.select.list.search.set("Wen");
    b.tester.frame();
    try testing.expectEqualStrings("Wen", b.shown.select.list.search.text());
    try testing.expect(!b.tester.hasText("Gothic"));
}

test "a composition that is left or cancelled is never entered" {
    var b: Bench(Typing, Typing.show) = undefined;
    try b.init();
    defer b.deinit();
    const field = &b.shown.field;
    // Left by a click elsewhere, by Tab, and by a click that moves the caret.
    for (0..3) |way| {
        b.tester.click(100, 36);
        compose(&b.tester, "ni");
        switch (way) {
            0 => b.tester.click(500, 500),
            1 => b.keys(&.{.tab}),
            else => b.tester.click(40 + 16, 36),
        }
        b.tester.settle(0.5);
        try testing.expectEqualStrings("", field.buffer.text());
        try testing.expectEqualStrings("", field.text());
        try testing.expectEqual(0, b.shown.changed);
    }
    // Cancelled by the input method, over a selection.
    b.tester.click(100, 36);
    b.tester.typeText("abc");
    b.tester.textOps(&.{.{ .command = .select_all }});
    compose(&b.tester, "ni");
    compose(&b.tester, "");
    try testing.expectEqualStrings("abc", field.buffer.text());
    try testing.expectEqual(1, b.shown.changed);
}

test "what was committed of a composition stays" {
    var b: Bench(Typing, Typing.show) = undefined;
    try b.init();
    defer b.deinit();
    b.tester.click(100, 36);
    compose(&b.tester, "nihao");
    b.tester.textOps(&.{ .{ .insert = "你" }, .{ .set_marked = .{ .text = "hao", .sel_start = 3, .sel_len = 0 } } });
    try testing.expectEqual(0, b.shown.changed);
    b.tester.click(500, 500);
    b.tester.settle(0.5);
    try testing.expectEqualStrings("你", b.shown.field.text());
    try testing.expectEqual(1, b.shown.changed);
}

const Sources = struct {
    order: preferences.Sources = (preferences.Settings{}).sources,

    fn show(self: *Sources, f: Frame) void {
        var section: Section = .begin(f, "Sources", null, theme.window_width / 2);
        _ = section.sources(&self.order);
        section.end();
    }

    /// Where the first of the usual order is now.
    fn expectFirst(self: *const Sources, place: usize) !void {
        try testing.expectEqual((Sources{}).order[0].provider, self.order[place].provider);
    }
};

test "a source that moves keeps the keyboard, on its other button at an end" {
    var b: Bench(Sources, Sources.show) = undefined;
    try b.init();
    defer b.deinit();
    // The first stop is the first source's "down": its "up" is off.
    b.keys(&.{.tab});
    for ([_]usize{ 1, 2, 3, 2, 1, 0, 1 }) |place| {
        b.keys(&.{.enter});
        try b.shown.expectFirst(place);
    }
}

test "a colour from outside is taken over, but not into a half typed value" {
    var b: Bench(Coloring, Coloring.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter });
    b.tester.settle(0.2);
    b.shown.value = 0x0000ff;
    b.tester.frame();
    try testing.expectEqualStrings("0000FF", b.shown.select.picker.hex.text());
    b.keys(&.{.left});
    try testing.expectEqual(0x0303ff, b.shown.value);
    b.keys(&.{ .tab, .tab });
    b.tester.textOps(&.{.{ .command = .select_all }});
    b.tester.typeText("12");
    b.shown.value = 0x00ff00;
    b.tester.frame();
    try testing.expectEqualStrings("12", b.shown.select.picker.hex.text());
}

test "a choice from outside takes the mark of an open list with it" {
    var list: Bench(Listing, Listing.show) = undefined;
    try list.init();
    defer list.deinit();
    list.keys(&.{ .tab, .enter });
    list.shown.chosen = 2;
    list.tester.frame();
    list.keys(&.{.enter});
    try testing.expectEqual(2, list.shown.chosen);
    var fonts: Bench(Fonts, Fonts.show) = undefined;
    try fonts.init();
    defer fonts.deinit();
    fonts.keys(&.{ .tab, .enter });
    fonts.shown.chosen = try .from("WenKai");
    fonts.tester.frame();
    fonts.keys(&.{.enter});
    try fonts.shown.expect("WenKai");
    try testing.expectEqual(0, fonts.shown.changes);
}

test "while the pointer holds a slider, keys and screen readers do not move it" {
    var b: Bench(Sliding, Sliding.show) = undefined;
    try b.init();
    defer b.deinit();
    b.tester.down(60, 36);
    b.tester.move(100, 36);
    const value = b.shown.value;
    b.keys(&.{.right});
    b.tester.up();
    b.tester.settle(0.5);
    try testing.expectEqual(value, b.shown.value);
    try testing.expectEqual(0, b.shown.sets);
    // A step past a limit sets nothing.
    b.keys(&.{ .tab, .end });
    const sets = b.shown.sets;
    b.tester.ctx.input.a11y_step = .{ .id = b.tester.ctx.focus, .dir = 1 };
    b.tester.frame();
    try testing.expectEqual(sets, b.shown.sets);
}

test "while the pointer holds a scale of the picker, neither keys nor typing change the colour" {
    var b: Bench(Coloring, Coloring.show) = undefined;
    try b.init();
    defer b.deinit();
    const at = tests.pressShades(&b.tester);
    const value = b.shown.value;
    const moves = b.shown.moves;
    b.keys(&.{.right});
    b.keys(&.{ .tab, .tab });
    b.tester.textOps(&.{.{ .command = .select_all }});
    b.tester.typeText("123456");
    try testing.expectEqual(value, b.shown.value);
    try testing.expectEqual(moves, b.shown.moves);
    b.tester.move(at.x + 10, at.y);
    try testing.expectEqual(moves + 1, b.shown.moves);
}

/// A list that becomes shorter.
const Shrinking = struct {
    select: Select = .{},
    names: []const []const u8 = &.{ "one", "two", "three" },
    chosen: []const u8 = "one",

    fn show(self: *Shrinking, f: Frame) void {
        if (self.select.named(f, self.names, self.chosen, .{ .name = "List" })) |name| self.chosen = name;
    }
};

test "a list that becomes shorter while it is open takes its mark along, and one without the choice is off" {
    var b: Bench(Shrinking, Shrinking.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter, .down, .down });
    b.shown.names = b.shown.names[0..2];
    b.keys(&.{.enter});
    try testing.expectEqualStrings("two", b.shown.chosen);
    b.keys(&.{.enter});
    b.shown.names = &.{ "one", "three" };
    b.tester.frame();
    b.keys(&.{.enter});
    b.tester.click(100, 36);
    try testing.expectEqualStrings("two", b.shown.chosen);
}

const Results = struct {
    selected: usize = 0,
    changed: usize = 0,
    activated: usize = 0,

    fn show(self: *Results, f: Frame) void {
        var all: [2]results.Result = undefined;
        for (&all, [_][]const u8{ "first", "second" }) |*result, name| result.* = .{ .song = name, .by = "", .source = "", .words = true, .length = "", .difference = "" };
        switch (results.list(f, "", &all, &self.selected, theme.window_width / 2 + theme.font_list, theme.result_rows * theme.result_height)) {
            .none => {},
            .changed => self.changed += 1,
            .activated => self.activated += 1,
        }
    }
};

test "Enter and a double click use a result, apart from selecting it" {
    var b: Bench(Results, Results.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .down });
    try testing.expectEqual(1, b.shown.changed);
    try testing.expectEqual(0, b.shown.activated);
    b.keys(&.{.enter});
    try testing.expectEqual(1, b.shown.activated);
    const row = b.tester.findText("first").?;
    b.tester.click(row.x, row.y + row.h / 2);
    try testing.expectEqual(2, b.shown.changed);
    try testing.expectEqual(1, b.shown.activated);
    b.tester.doubleClick(row.x, row.y + row.h / 2);
    try testing.expectEqual(2, b.shown.activated);
    // Below the last row is the list itself, where a click means nothing.
    b.tester.click(row.x, row.y + 3 * theme.result_height);
    try testing.expectEqual(2, b.shown.activated);
}

test "Tab out of a popup goes on to what follows" {
    var fonts: Bench(Fonts, Fonts.show) = undefined;
    try fonts.init();
    defer fonts.deinit();
    fonts.keys(&.{ .tab, .enter });
    fonts.tester.settle(0.2);
    fonts.keys(&.{ .tab, .enter });
    try testing.expect(!fonts.shown.select.open);
    try testing.expectEqual(1, fonts.after);
    var colour: Bench(Coloring, Coloring.show) = undefined;
    try colour.init();
    defer colour.deinit();
    colour.keys(&.{ .tab, .enter });
    colour.tester.settle(0.2);
    colour.keys(&.{ .tab, .tab, .tab, .enter });
    try testing.expect(!colour.shown.select.open);
    try testing.expectEqual(1, colour.after);
}

test "choosing the current font is no change" {
    var b: Bench(Fonts, Fonts.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter, .enter });
    try testing.expect(!b.shown.select.open);
    try testing.expectEqual(0, b.shown.changes);
}

/// Two popups' openers at the bottom right corner of the window, and a list too long for it.
const Corner = struct {
    fonts: FontSelect = .{ .families = &.{} },
    select: Select = .{},
    chosen: usize = 0,

    pub fn deinit(self: *Corner) void {
        self.fonts.deinit();
    }

    fn show(self: *Corner, f: Frame) void {
        var items: [theme.title_bar_height][]const u8 = @splat("name");
        items[items.len - 1] = "last";
        _ = f.c.open(.{ .fixed = true, .absolute = true, .offset = .{ .x = f.c.size.w - theme.control_column, .y = f.c.size.h / 2 } }, null);
        defer f.c.end();
        _ = self.fonts.show(f, Fonts.system, .{ .name = "Font" });
        _ = self.select.show(f, &items, &self.chosen, .{ .name = "List" });
    }

    fn popupInside(t: *ui.Tester) !void {
        const rect = for (t.ctx.a11y_items.items) |item| {
            if (item.role == .listbox) break t.ctx.rects.get(item.id).?;
        } else return error.NoList;
        try testing.expect(rect.x >= 0 and rect.y >= 0 and rect.x + rect.w <= theme.window_width and rect.y + rect.h <= theme.window_height);
    }
};

test "a popup is whole inside the window, and a long list scrolls" {
    var b: Bench(Corner, Corner.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter });
    b.tester.settle(0.5);
    try Corner.popupInside(&b.tester);
    b.keys(&.{ .escape, .tab, .enter });
    b.tester.settle(0.5);
    try Corner.popupInside(&b.tester);
    for (1..theme.title_bar_height) |_| b.keys(&.{.down});
    b.tester.settle(0.5);
    const last = b.tester.findText("last").?;
    try testing.expect(last.y >= 0 and last.y + last.h <= theme.window_height);
}
