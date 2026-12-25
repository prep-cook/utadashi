//! What the components do with the keyboard, the pointer and an input method, drawn offscreen.

const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const button = @import("button.zig").button;
const segments = @import("segments.zig").segments;
const slider = @import("slider.zig").slider;
const toggle = @import("toggle.zig").toggle;
const Select = @import("select.zig").Select;
const FontSelect = @import("fonts.zig").FontSelect;
const ColorSelect = @import("color.zig").ColorSelect;
const Field = @import("field.zig").Field;
const FontName = @import("preferences").FontName;
const results = @import("results.zig");
const Catalogue = @import("catalogue.zig").Catalogue;
const frame = @import("frame.zig");
const Frame = frame.Frame;

/// One component at 20, 20, above a button "after", and what they reported.
pub fn Bench(comptime Shown: type, comptime show: fn (*Shown, Frame) void) type {
    return struct {
        const Self = @This();
        shown: Shown = .{},
        after: usize = 0,
        tester: ui.Tester = undefined,

        pub fn init(self: *Self) !void {
            icons.register();
            self.* = .{};
            try self.tester.init(testing.allocator, .init(self, view), .{ .width = theme.window_width, .height = theme.window_height, .scale = 1 });
            self.tester.settle(1);
        }

        pub fn deinit(self: *Self) void {
            self.tester.deinit();
            if (@hasDecl(Shown, "deinit")) self.shown.deinit();
        }

        fn view(self: *Self, c: *ui.Context) void {
            const f: Frame = .init(c, .en);
            _ = c.open(.{ .padding = .all(theme.box_margin), .gap = theme.font_list, .align_items = .start }, null);
            defer c.end();
            show(&self.shown, f);
            if (button(f, "after", .{})) self.after += 1;
        }

        pub fn keys(self: *Self, list: []const frame.Key) void {
            for (list) |key| self.tester.key(key);
        }
    };
}

pub const Typing = struct {
    field: Field = .{},
    changed: usize = 0,
    submitted: usize = 0,

    pub fn show(self: *Typing, f: Frame) void {
        const event = self.field.show(f, .{ .icon = .search, .name = "Song", .width = theme.control_column });
        if (event.changed) self.changed += 1;
        if (event.submitted) self.submitted += 1;
    }
    fn deinit(self: *Typing) void {
        self.field.deinit();
    }
};

test "a composition is reported when it is committed, and once" {
    var b: Bench(Typing, Typing.show) = undefined;
    try b.init();
    defer b.deinit();
    // The icon is part of the field's face.
    b.tester.click(30, 36);
    b.tester.textOps(&.{.{ .set_marked = .{ .text = "ni", .sel_start = 2, .sel_len = 0 } }});
    b.tester.textOps(&.{.{ .set_marked = .{ .text = "nihao", .sel_start = 5, .sel_len = 0 } }});
    try testing.expectEqualStrings("nihao", b.shown.field.buffer.text());
    try testing.expectEqual(0, b.shown.changed);
    b.tester.textOps(&.{ .unmark, .{ .insert = "你好" } });
    b.tester.settle(0.5);
    try testing.expectEqual(1, b.shown.changed);
}

test "a text that its owner gave is no change" {
    var b: Bench(Typing, Typing.show) = undefined;
    try b.init();
    defer b.deinit();
    b.shown.field.set("given");
    b.tester.settle(0.5);
    try testing.expectEqual(0, b.shown.changed);
}

test "Enter submits, but only confirms a composition" {
    var b: Bench(Typing, Typing.show) = undefined;
    try b.init();
    defer b.deinit();
    b.tester.click(100, 36);
    b.tester.textOps(&.{.{ .set_marked = .{ .text = "ni", .sel_start = 2, .sel_len = 0 } }});
    b.keys(&.{.enter});
    try testing.expectEqual(0, b.shown.submitted);
    b.tester.textOps(&.{.unmark});
    b.keys(&.{.enter});
    try testing.expectEqual(1, b.shown.submitted);
}

test "the clear button empties the field and leaves it the keyboard" {
    var b: Bench(Typing, Typing.show) = undefined;
    try b.init();
    defer b.deinit();
    b.tester.click(100, 36);
    b.tester.typeText("abc");
    b.tester.click(20 + 184 - 16, 36);
    try testing.expectEqualStrings("", b.shown.field.text());
    b.tester.typeText("d");
    try testing.expectEqualStrings("d", b.shown.field.text());
    try testing.expect(b.shown.changed >= 2);
}

pub const Sliding = struct {
    value: i32 = theme.catalogue_size,
    state: frame.State = .live,
    moves: usize = 0,
    sets: usize = 0,

    pub fn show(self: *Sliding, f: Frame) void {
        switch (slider(f, &self.value, .{ .name = "Size", .min = theme.catalogue_sizes[0], .max = theme.catalogue_sizes[1], .state = self.state })) {
            .none => {},
            .moving => self.moves += 1,
            .set => self.sets += 1,
        }
    }
};

test "a drag tells of each value, and its end is not for the slider to tell" {
    var b: Bench(Sliding, Sliding.show) = undefined;
    try b.init();
    defer b.deinit();
    b.tester.down(60, 36);
    b.tester.move(100, 36);
    b.tester.move(400, 36);
    try testing.expectEqual(96, b.shown.value);
    try testing.expectEqual(0, b.shown.sets);
    try testing.expect(b.shown.moves >= 2);
    const moves = b.shown.moves;
    b.tester.up();
    b.tester.settle(0.5);
    try testing.expectEqual(moves, b.shown.moves);
    try testing.expectEqual(0, b.shown.sets);
}

test "keys move a slider inside its limits" {
    var b: Bench(Sliding, Sliding.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .right, .up, .left });
    try testing.expectEqual(41, b.shown.value);
    try testing.expectEqual(3, b.shown.sets);
    b.keys(&.{ .end, .right });
    try testing.expectEqual(96, b.shown.value);
    b.keys(&.{ .home, .left });
    try testing.expectEqual(16, b.shown.value);
    try testing.expectEqual(5, b.shown.sets);
}

test "a disabled slider takes neither the pointer nor the keyboard" {
    var b: Bench(Sliding, Sliding.show) = undefined;
    try b.init();
    defer b.deinit();
    b.shown.state = .disabled;
    b.tester.frame();
    b.keys(&.{ .tab, .right, .enter });
    b.tester.click(100, 36);
    try testing.expectEqual(40, b.shown.value);
    // Tab went past it.
    try testing.expectEqual(1, b.after);
    // Nor a step of a screen reader.
    for (b.tester.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, "Size")) continue;
        b.tester.ctx.input.a11y_step = .{ .id = item.id, .dir = 1 };
        b.tester.frame();
        break;
    } else return error.NoSlider;
    try testing.expectEqual(40, b.shown.value);
}

const Switching = struct {
    on: bool = false,
    changes: usize = 0,

    fn show(self: *Switching, f: Frame) void {
        if (toggle(f, &self.on, "Translation", .live)) self.changes += 1;
    }
};

test "a switch answers a click, Space and Enter" {
    var b: Bench(Switching, Switching.show) = undefined;
    try b.init();
    defer b.deinit();
    b.tester.click(30, 30);
    try testing.expect(b.shown.on);
    b.tester.typeText(" ");
    try testing.expect(!b.shown.on);
    b.keys(&.{.enter});
    try testing.expect(b.shown.on);
    try testing.expectEqual(3, b.shown.changes);
}

const Choosing = struct {
    chosen: usize = 0,
    changes: usize = 0,

    fn show(self: *Choosing, f: Frame) void {
        const items = [_]@import("segments.zig").Item{ .{ .text = "one" }, .{ .text = "two" }, .{ .text = "three" } };
        if (segments(f, &items, &self.chosen, .{ .name = "Style" })) self.changes += 1;
    }
};

test "segments are one stop for Tab, and the arrows choose" {
    var b: Bench(Choosing, Choosing.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .left, .right, .right, .right });
    try testing.expectEqual(2, b.shown.chosen);
    try testing.expectEqual(2, b.shown.changes);
    b.keys(&.{ .tab, .enter });
    try testing.expectEqual(1, b.after);
}

test "a click on a segment gives the arrows to them" {
    var b: Bench(Choosing, Choosing.show) = undefined;
    try b.init();
    defer b.deinit();
    b.tester.click(100, 36);
    try testing.expectEqual(1, b.shown.chosen);
    b.keys(&.{.right});
    try testing.expectEqual(2, b.shown.chosen);
}

pub const Listing = struct {
    select: Select = .{},
    chosen: usize = 0,
    changes: usize = 0,

    pub fn show(self: *Listing, f: Frame) void {
        if (self.select.show(f, &.{ "system", "traditional", "simplified" }, &self.chosen, .{ .name = "Script" })) self.changes += 1;
    }
};

test "a select list is used from the keyboard" {
    var b: Bench(Listing, Listing.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter });
    try testing.expect(b.shown.select.open);
    b.keys(&.{ .up, .down, .down, .down, .enter });
    try testing.expect(!b.shown.select.open);
    try testing.expectEqual(2, b.shown.chosen);
    try testing.expectEqual(1, b.shown.changes);
    b.keys(&.{ .down, .up, .escape });
    try testing.expect(!b.shown.select.open);
    try testing.expectEqual(2, b.shown.chosen);
    b.keys(&.{ .enter, .tab });
    b.tester.settle(0.5);
    try testing.expect(!b.shown.select.open);
}

test "a press outside a popup only closes it" {
    var b: Bench(Listing, Listing.show) = undefined;
    try b.init();
    defer b.deinit();
    b.tester.click(100, 36);
    try testing.expect(b.shown.select.open);
    try b.tester.clickText("after");
    try testing.expect(!b.shown.select.open);
    try testing.expectEqual(0, b.after);
    try b.tester.clickText("after");
    try testing.expectEqual(1, b.after);
    b.tester.click(100, 36);
    try b.tester.clickText("simplified");
    try testing.expectEqual(2, b.shown.chosen);
}

pub const Fonts = struct {
    select: FontSelect = .{ .families = &.{ "Noto Serif", "Noto Mono", "WenKai", "Gothic", "Mincho" } },
    chosen: FontName = system,
    changes: usize = 0,

    pub fn show(self: *Fonts, f: Frame) void {
        self.chosen = self.select.show(f, self.chosen, .{ .name = "Font" }) orelse return;
        self.changes += 1;
    }

    pub const system = FontName.from("sans-serif") catch unreachable;

    pub fn expect(self: *const Fonts, name: []const u8) !void {
        try testing.expectEqualStrings(name, self.chosen.slice());
    }
    fn deinit(self: *Fonts) void {
        self.select.deinit();
    }
};

test "typing narrows the fonts, and Enter takes the marked one" {
    var b: Bench(Fonts, Fonts.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter });
    b.tester.typeText("noto");
    try testing.expect(!b.tester.hasText("WenKai"));
    b.keys(&.{ .down, .enter });
    try b.shown.expect("Noto Mono");
    try testing.expect(!b.shown.select.open);
    // The control has the keyboard again, and the search starts anew.
    b.keys(&.{.enter});
    try testing.expect(b.tester.hasText("WenKai"));
    b.tester.typeText("nothing like it");
    b.keys(&.{.enter});
    try b.shown.expect("Noto Mono");
    b.keys(&.{.escape});
    try testing.expect(!b.shown.select.open);
}

test "the arrows of a composition do not walk the fonts" {
    var b: Bench(Fonts, Fonts.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter });
    b.tester.textOps(&.{.{ .set_marked = .{ .text = "o", .sel_start = 1, .sel_len = 0 } }});
    // Nor does what is only being composed narrow them down.
    try testing.expect(b.tester.hasText("WenKai"));
    const marked = b.shown.select.list.marked;
    b.keys(&.{.down});
    try testing.expectEqual(marked, b.shown.select.list.marked);
}

test "the marked font is scrolled into view" {
    var b: Bench(Fonts, Fonts.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter, .down, .down, .down, .down, .down, .down });
    b.tester.settle(0.5);
    const row = b.tester.findText("Mincho").?;
    const popup = 20 + theme.control_height + theme.s1;
    try testing.expect(row.y + row.h <= popup + @import("fonts.zig").list_height);
}

pub const Coloring = struct {
    select: ColorSelect = .{},
    value: u24 = theme.rgb(theme.hues[0]),
    moves: usize = 0,
    sets: usize = 0,

    pub fn show(self: *Coloring, f: Frame) void {
        switch (self.select.show(f, &self.value, .{ .name = "Colour" })) {
            .none => {},
            .moving => self.moves += 1,
            .set => self.sets += 1,
        }
    }
    fn deinit(self: *Coloring) void {
        self.select.deinit();
    }
};

test "a colour is picked from the keyboard" {
    var b: Bench(Coloring, Coloring.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter });
    b.tester.settle(0.2);
    try testing.expect(b.shown.select.open);
    b.keys(&.{.left});
    try testing.expectEqual(0xff0303, b.shown.value);
    b.keys(&.{ .right, .tab, .right });
    try testing.expectEqual(0xff0900, b.shown.value);
    b.keys(&.{.escape});
    try testing.expect(!b.shown.select.open);
    b.keys(&.{.enter});
    try testing.expect(b.shown.select.open);
}

/// Opens the picker and presses the middle of its shades.
pub fn pressShades(t: *ui.Tester) ui.Point {
    t.click(100, 36);
    t.settle(0.2);
    const at: ui.Point = .{
        .x = 20 + theme.control_column + 2 * theme.s3 - @import("color.zig").picker_width + 60,
        .y = 20 + theme.control_height + theme.s1 + theme.s3 + 40,
    };
    t.down(at.x, at.y);
    return at;
}

test "a drag in the picker tells of its colours, and Escape closes it with the last one" {
    var b: Bench(Coloring, Coloring.show) = undefined;
    try b.init();
    defer b.deinit();
    const at = pressShades(&b.tester);
    b.tester.move(at.x + 40, at.y + 10);
    b.tester.move(at.x + 60, at.y + 20);
    try testing.expect(b.shown.moves >= 2);
    const reached = b.shown.value;
    b.keys(&.{.escape});
    try testing.expect(!b.shown.select.open);
    b.tester.up();
    b.tester.settle(0.5);
    try testing.expectEqual(reached, b.shown.value);
    try testing.expectEqual(0, b.shown.sets);
}

test "a typed value counts when it is whole" {
    var b: Bench(Coloring, Coloring.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .enter });
    b.tester.settle(0.2);
    b.keys(&.{ .tab, .tab });
    b.tester.textOps(&.{.{ .command = .select_all }});
    b.tester.typeText("#7dc4");
    try testing.expectEqual(0xff0000, b.shown.value);
    b.tester.typeText("xe4");
    try testing.expectEqual(0x7dc4e4, b.shown.value);
    try testing.expectEqualStrings("7DC4E4", b.shown.select.picker.hex.text());
}

const Results = struct {
    selected: usize = 0,

    fn show(self: *Results, f: Frame) void {
        const names = [_][]const u8{ "first", "second", "third", "fourth", "fifth", "sixth" };
        var all: [names.len]results.Result = undefined;
        for (&all, names) |*result, name| result.* = .{ .song = name, .by = "", .source = "", .words = true, .length = "", .difference = "" };
        _ = results.list(f, "", &all, &self.selected, theme.font_list + theme.window_width / 2, theme.result_rows * theme.result_height);
    }
};

test "the arrows choose a result and keep it in view" {
    var b: Bench(Results, Results.show) = undefined;
    try b.init();
    defer b.deinit();
    b.keys(&.{ .tab, .up, .down, .end, .down });
    try testing.expectEqual(5, b.shown.selected);
    b.tester.settle(0.5);
    const row = b.tester.findText("sixth").?;
    try testing.expect(row.y + row.h <= 20 + theme.result_rows * theme.result_height);
}

const Page = struct {
    catalogue: Catalogue,

    fn view(self: *Page, c: *ui.Context) void {
        self.catalogue.show(.init(c, .en));
    }
};

test "every stop of the catalogue has a name for a screen reader" {
    icons.register();
    var page: Page = .{ .catalogue = undefined };
    page.catalogue.init();
    defer page.catalogue.deinit();
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&page, Page.view), .{ .width = theme.window_width, .height = theme.window_height, .scale = 1 });
    defer t.deinit();
    t.settle(0.5);
    var stops: usize = 0;
    var first: u64 = 0;
    while (stops < 100) : (stops += 1) {
        t.key(.tab);
        if (t.ctx.focus == first) break;
        if (first == 0) first = t.ctx.focus;
        const named = for (t.ctx.a11y_items.items) |item| {
            if (item.id == t.ctx.focus) break item.label.len > 0;
        } else false;
        try testing.expect(named);
    }
    try testing.expect(stops > 20 and stops < 100);
}

test "the colours follow the system while the window is open" {
    var b: Bench(Switching, Switching.show) = undefined;
    try b.init();
    defer b.deinit();
    try testing.expectEqual(theme.light.window, b.tester.ctx.theme.background);
    b.tester.theme = ui.Theme.dark_theme;
    b.tester.settle(0.5);
    try testing.expectEqual(theme.dark.window, b.tester.ctx.theme.background);
}

test {
    _ = @import("tests_changes.zig");
}
