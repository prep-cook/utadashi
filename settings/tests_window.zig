//! The settings window against a stand-in for the resident program, over a real socket.

const std = @import("std");
const testing = std.testing;
const nanoui = @import("nanoui");
const link = @import("link");
const preferences = @import("preferences");
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const tests_connection = @import("tests_connection.zig");
const Line = tests_connection.Line;
const usual = tests_connection.usual;
const outputs = tests_connection.outputs;
const Window = @import("window.zig").Window;
const Frame = @import("frame.zig").Frame;
const titlebar = @import("titlebar.zig");
const button_layout = @import("button_layout.zig");
const ui = nanoui.ui;
const Settings = preferences.Settings;
const gpa = testing.allocator;

/// The middles of the four rows of a page, of its controls in either column, and of its pages.
pub const rows = [_]f32{ 413, 462, 511, 560 };
pub const left = 268;
pub const right = 636;
pub const left_switch = 341;
pub const right_switch = 709;
const tabs = [_]f32{ 200, 320, 440, 560 };

pub const Bench = struct {
    line: Line,
    window: Window,
    tester: ui.Tester,
    wallpaper: ?ui.DecodedImage = null,

    pub fn init(self: *Bench, state: link.State) !void {
        icons.register();
        self.wallpaper = null;
        try self.line.init();
        errdefer self.line.deinit();
        try self.line.server.send(.{ .state = state });
        const told = (try self.line.connection.answer(theme.patience)).?;
        self.window = .init(gpa, .init(&self.line.connection, told), .en);
        errdefer self.window.deinit();
        self.window.controls.font.families = &.{ "Font One", "Font Two" };
        try self.tester.init(gpa, .init(self, view), .{ .width = theme.window_width, .height = theme.window_height, .scale = 1 });
        self.tester.settle(0.5);
    }

    pub fn deinit(self: *Bench) void {
        self.tester.deinit();
        self.window.deinit();
        self.line.deinit();
    }

    fn view(self: *Bench, c: *ui.Context) void {
        _ = c.open(.{ .width = .fill, .height = .fill }, null);
        defer c.end();
        const f: Frame = .init(c, self.window.language());
        _ = titlebar.titleBar(f, "Settings", button_layout.default, false);
        self.window.show(f, self.wallpaper);
    }

    /// The program tells `state`.
    pub fn tell(self: *Bench, state: link.State) !void {
        try self.line.server.send(.{ .state = state });
        try self.line.connection.client.handle(std.posix.POLL.IN);
        self.window.choices.take(self.line.connection.client.next().?.message);
        self.tester.frame();
    }

    pub fn page(self: *Bench, index: usize) void {
        self.tester.click(tabs[index], 64);
        self.tester.settle(0.3);
    }

    pub fn click(self: *Bench, x: f32, row: usize) void {
        self.tester.click(x, rows[row]);
        self.tester.settle(0.3);
    }

    /// Opens the list at `x`, `row` and takes `name`.
    pub fn choose(self: *Bench, x: f32, row: usize, name: []const u8) !void {
        self.click(x, row);
        try self.tester.clickText(name);
        self.tester.settle(0.3);
    }

    /// Gives the keyboard to the control of this name.
    pub fn focus(self: *Bench, name: []const u8) !void {
        for (0..40) |_| {
            self.tester.key(.tab);
            for (self.tester.ctx.a11y_items.items) |item| {
                if (item.id == self.tester.ctx.focus and std.mem.eql(u8, item.label, name)) return;
            }
        }
        return error.NoSuchControl;
    }

    /// Types a value into the picker at `x`, `row`.
    fn color(self: *Bench, x: f32, row: usize, digits: []const u8) void {
        self.click(x, row);
        for (0..2) |_| self.tester.key(.tab);
        self.tester.textOps(&.{.{ .command = .select_all }});
        self.tester.typeText(digits);
        self.tester.key(.escape);
        self.tester.settle(0.3);
    }

    pub fn expectCommit(self: *Bench, change: preferences.Change) !void {
        try self.line.expect(&.{.{ .change = .{ .change = change, .commit = true } }});
    }

    /// Takes what a drag has sent: how many previews, and then its commits.
    pub fn drag(self: *Bench) ![2]usize {
        try self.line.turn();
        var counts: [2]usize = @splat(0);
        while (self.line.server.next()) |event| {
            defer event.message.deinit();
            const commit = event.message.value.change.commit;
            // No preview comes after the commit.
            if (counts[1] > 0) try testing.expect(commit);
            counts[@intFromBool(commit)] += 1;
        }
        return counts;
    }
};

test "each control of the appearance sends its change, committed" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    // What was only shown is not sent.
    try b.line.expect(&.{});
    try b.choose(left, 0, "Font Two");
    try b.expectCommit(.{ .font = try .from("Font Two") });
    try b.choose(left, 0, "System sans-serif");
    try b.expectCommit(.{ .font = try .from("sans-serif") });
    b.color(left, 2, "123456");
    try b.expectCommit(.{ .accent = 0x123456 });
    b.color(left, 3, "abcdef");
    try b.expectCommit(.{ .text = 0xabcdef });
    b.color(right, 1, "654321");
    try b.expectCommit(.{ .background = 0x654321 });
    try b.tester.clickText("Clear");
    try b.expectCommit(.{ .material = .clear });
    try b.tester.clickText("Frosted");
    try b.expectCommit(.{ .material = .frosted });
}

test "sizes are whole pixels, and transparency is what opacity leaves" {
    var b: Bench = undefined;
    var state = usual;
    state.settings.size = 39.6;
    state.settings.opacity = 0.7;
    try b.init(state);
    defer b.deinit();
    try testing.expect(b.tester.hasText("40 px"));
    try testing.expect(b.tester.hasText("30%"));
    try b.focus("Size");
    b.tester.key(.right);
    try b.expectCommit(.{ .size = 41 });
    try b.focus("Transparency");
    b.tester.key(.right);
    try b.expectCommit(.{ .opacity = 0.69 });
    b.tester.key(.end);
    try b.expectCommit(.{ .opacity = 0 });
}

test "each control of the lyrics sends its change, and a source keeps the keyboard" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.page(1);
    b.click(left_switch, 0);
    try b.expectCommit(.{ .translation = false });
    b.click(left_switch, 1);
    try b.expectCommit(.{ .context = true });
    try b.choose(left, 2, "Do not convert");
    try b.expectCommit(.{ .script = .as_is });
    b.click(right_switch, 1);
    try b.expectCommit(.{ .sources = .{ .{ .provider = .netease }, .{ .provider = .kugou, .enabled = false }, .{ .provider = .qqmusic }, .{ .provider = .lrclib } } });
    // The first one's "down", with the pointer and then with the keyboard.
    b.click(660, 0);
    try b.expectCommit(.{ .sources = .{ .{ .provider = .kugou, .enabled = false }, .{ .provider = .netease }, .{ .provider = .qqmusic }, .{ .provider = .lrclib } } });
    b.tester.key(.enter);
    try b.expectCommit(.{ .sources = .{ .{ .provider = .kugou, .enabled = false }, .{ .provider = .qqmusic }, .{ .provider = .netease }, .{ .provider = .lrclib } } });
}

test "every lyric source is inside the window, with the margin of a page under the last" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.page(1);
    const last = b.tester.findText("LRCLIB").?;
    const hint = b.tester.findText("Line timing").?;
    try testing.expectEqual(rows[3], (last.y + hint.y + hint.h) / 2);
    try testing.expectEqual(theme.window_height - theme.s5, rows[3] + theme.row / 2);
    // Each row is at its place: none was made lower to fit.
    for ([_][]const u8{ "NetEase Music", "KuGou Music", "QQ Music", "LRCLIB" }, rows) |name, middle| {
        const label = b.tester.findText(name).?;
        try testing.expectEqual(middle - rows[3], label.y - last.y);
    }
}

test "the two frames of a page are equally high" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    for (0..tabs.len) |page| {
        b.page(page);
        var heights: [2]f32 = undefined;
        var found: usize = 0;
        for (b.tester.ctx.a11y_items.items) |item| {
            if (item.role != .group or item.node_index >= b.tester.ctx.nodes.items.len) continue;
            const style = b.tester.ctx.nodes.items[item.node_index].style;
            if (!std.meta.eql(style.gap, theme.s2)) continue;
            var last: usize = item.node_index;
            for (b.tester.ctx.nodes.items[item.node_index + 1 ..], item.node_index + 1..) |node, index| {
                if (node.style.radius == theme.radius_large) {
                    last = index;
                    break;
                }
            }
            heights[found] = b.tester.ctx.nodes.items[last].rect.h;
            found += 1;
            if (found == 2) break;
        }
        try testing.expectEqual(2, found);
        try testing.expectEqual(heights[0], heights[1]);
    }
}

test "each general control sends its change, and the language changes the window at once" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.page(3);
    b.click(right_switch, 0);
    try b.line.expect(&.{.{ .autostart = true }});
    try testing.expect(b.tester.hasText("Startup"));
    try b.choose(left, 0, "繁體中文");
    try b.expectCommit(.{ .language = .zh_tw });
    try testing.expect(b.tester.hasText("啟動"));
    try b.choose(left, 0, "跟隨系統");
    try b.expectCommit(.{ .language = .system });
    try testing.expect(b.tester.hasText("Startup"));
}

test "a drag sends previews and one commit" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.tester.down(200, rows[1]);
    for (0..8) |i| b.tester.move(210 + 10 * @as(f32, @floatFromInt(i)), rows[1]);
    b.tester.settle(0.3);
    const held = try b.drag();
    try testing.expect(held[0] >= 8 and held[0] <= 9);
    try testing.expectEqual(0, held[1]);
    b.tester.up();
    b.tester.settle(0.3);
    try testing.expectEqual([2]usize{ 0, 1 }, try b.drag());
    // The picker of the sung part opens above or below: its box of shades is wide.
    b.click(left, 2);
    const box = b.tester.findText("FFFFFF").?;
    b.tester.down(box.x + 20, box.y - 80);
    b.tester.move(box.x + 60, box.y - 70);
    b.tester.move(box.x + 80, box.y - 60);
    b.tester.up();
    b.tester.settle(0.3);
    const counts = try b.drag();
    try testing.expect(counts[0] >= 2 and counts[0] <= 3);
    try testing.expectEqual(1, counts[1]);
}

test "the blur of the whole desktop is set once, at the end of a drag" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    const before = b.window.preview.blur.count;
    b.tester.down(560, rows[3]);
    b.tester.move(580, rows[3]);
    b.tester.move(700, rows[3]);
    try b.line.expect(&.{});
    try testing.expect(b.window.preview.blur.count > before);
    b.tester.up();
    b.tester.settle(0.3);
    try b.line.expect(&.{.{ .blur_strength = 15 }});
}

test "a state from outside moves the controls and is not sent back" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    var state = usual;
    state.settings.size = 64;
    state.settings.accent = 0xabcdef;
    state.settings.language = .zh_cn;
    state.locked = true;
    state.output = "DP-2";
    try b.tell(state);
    b.tester.settle(0.5);
    try testing.expect(b.tester.hasText("64 px"));
    try testing.expect(b.tester.hasText("#ABCDEF"));
    try testing.expect(b.tester.hasText("未唱文字"));
    b.page(2);
    try testing.expect(b.tester.hasText("DP-2"));
    try testing.expect(b.window.choices.shown.locked);
    b.tester.settle(0.5);
    try b.line.expect(&.{});
}

test "a state does not move what is being dragged, but all else" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.tester.down(200, rows[1]);
    b.tester.move(250, rows[1]);
    const dragged = b.window.choices.shown.settings.size;
    var state = usual;
    state.settings.size = 90;
    state.settings.opacity = 0.1;
    try b.tell(state);
    try testing.expectEqual(dragged, b.window.choices.shown.settings.size);
    try testing.expect(b.tester.hasText("90%"));
    _ = try b.drag();
    b.tester.up();
    b.tester.settle(0.3);
    try b.expectCommit(.{ .size = dragged });
}

test "a change is shown at once, and the next state counts for it" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    try b.tester.clickText("Clear");
    try testing.expectEqual(.clear, b.window.choices.shown.settings.material);
    b.tester.advance(5);
    try testing.expectEqual(.clear, b.window.choices.shown.settings.material);
    // The program has it differently: it was changed elsewhere, or could not be done.
    var state = usual;
    state.settings.material = .blurred;
    try b.tell(state);
    try testing.expectEqual(.blurred, b.window.choices.shown.settings.material);
}

test "a drag whose page has gone ends once, where the pointer is let go" {
    for ([_]bool{ false, true }) |in_picker| {
        var b: Bench = undefined;
        try b.init(usual);
        defer b.deinit();
        if (in_picker) {
            b.click(left, 2);
            const box = b.tester.findText("FFFFFF").?;
            b.tester.down(box.x + 20, box.y - 80);
            b.tester.move(box.x + 60, box.y - 70);
        } else {
            b.tester.down(200, rows[1]);
            b.tester.move(250, rows[1]);
        }
        try testing.expect((try b.drag())[0] > 0);
        const reached = b.window.choices.shown.settings;
        try b.focus("Settings");
        b.tester.key(.right);
        try testing.expectEqual(1, b.window.page);
        b.tester.up();
        try b.expectCommit(if (in_picker) .{ .accent = reached.accent } else .{ .size = reached.size });
        // nanoui still knows the control when its page comes back soon.
        b.tester.key(.left);
        try testing.expectEqual(0, b.window.page);
        b.tester.settle(0.3);
        try b.line.expect(&.{});
    }
}

test "Escape in the middle of a drag keeps the colour that was reached" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.click(left, 2);
    const box = b.tester.findText("FFFFFF").?;
    b.tester.down(box.x + 20, box.y - 80);
    b.tester.move(box.x + 60, box.y - 70);
    const reached = b.window.choices.shown.settings.accent;
    b.tester.key(.escape);
    _ = try b.drag();
    b.tester.up();
    b.tester.settle(0.3);
    try b.expectCommit(.{ .accent = reached });
}

test "a blur strength that can no longer be set is not set by the end of its drag" {
    var lost: [3]link.State = @splat(usual);
    lost[0].blur_strength = null;
    lost[1].blurs = false;
    lost[2].settings.material = .clear;
    for (lost) |state| {
        var b: Bench = undefined;
        try b.init(usual);
        defer b.deinit();
        b.tester.down(560, rows[3]);
        b.tester.move(700, rows[3]);
        try testing.expectEqual(15, b.window.choices.shown.blur_strength);
        try b.tell(state);
        try testing.expectEqual(state.blur_strength, b.window.choices.shown.blur_strength);
        b.tester.move(600, rows[3]);
        b.tester.up();
        b.tester.settle(0.3);
        try b.line.expect(&.{});
    }
}

test "the blur strength is off where it does nothing" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    var clear = usual;
    clear.settings.material = .clear;
    var absent = usual;
    absent.blur_strength = null;
    for ([_]link.State{ clear, absent }) |state| {
        try b.tell(state);
        b.click(560, 3);
        try b.line.expect(&.{});
    }
    try testing.expect(!b.tester.hasText("Blur is off in KDE"));
}

test "without the desktop's blur the style is clear and cannot be chosen" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    var state = usual;
    state.blurs = false;
    try b.tell(state);
    try testing.expect(b.tester.hasText("Blur is off in KDE"));
    try b.tester.clickText("Blur");
    b.click(560, 3);
    try b.line.expect(&.{});
}

test "a font that is not installed is still the one that is shown" {
    var b: Bench = undefined;
    var state = usual;
    state.settings.font = try .from("Gone Font");
    try b.init(state);
    defer b.deinit();
    try testing.expect(b.tester.hasText("Gone Font"));
    try b.choose(left, 0, "Font One");
    try b.expectCommit(.{ .font = try .from("Font One") });
}

/// A title bar with the buttons of a layout, and what was last asked of it.
const Titled = struct {
    layout: button_layout.Layout,
    asked: titlebar.Action = .none,
    maximized: bool = false,

    fn view(self: *Titled, c: *ui.Context) void {
        _ = c.open(.{ .width = .fill, .height = .fill }, null);
        defer c.end();
        const action = titlebar.titleBar(.init(c, .en), "Settings", self.layout, self.maximized);
        if (action != .none) self.asked = action;
    }
};

test "buttons on the left are used there, and the right side then moves the window" {
    icons.register();
    var titled: Titled = .{ .layout = button_layout.parse("close,minimize,maximize:icon") };
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&titled, Titled.view), .{ .width = theme.window_width, .height = theme.window_height, .scale = 1 });
    defer tester.deinit();
    tester.settle(0.5);
    // The middle of the outermost icon, and how far the next one is.
    const edge = theme.s4 + theme.icon / 2;
    const step = theme.icon + theme.s4;
    const middle = theme.title_bar_height / 2;
    for ([_]titlebar.Action{ .close, .minimize, .maximize }, 0..) |wanted, i| {
        tester.click(edge + step * @as(f32, @floatFromInt(i)), middle);
        try testing.expectEqual(wanted, titled.asked);
    }
    titled.asked = .none;
    tester.click(theme.window_width - edge, middle);
    try testing.expectEqual(.none, titled.asked);
    // As nanoui asks on Linux where a title bar is hidden.
    try testing.expectEqual(.caption, tester.ctx.framePartAt(.{ .x = theme.window_width - edge, .y = middle }, true));
    try testing.expectEqual(.client, tester.ctx.framePartAt(.{ .x = edge, .y = middle }, true));
}

test "buttons on both sides are used where they stand" {
    icons.register();
    var titled: Titled = .{ .layout = button_layout.parse("close:maximize") };
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&titled, Titled.view), .{ .width = theme.window_width, .height = theme.window_height, .scale = 1 });
    defer tester.deinit();
    tester.settle(0.5);
    const edge = theme.s4 + theme.icon / 2;
    const middle = theme.title_bar_height / 2;
    tester.click(edge, middle);
    try testing.expectEqual(.close, titled.asked);
    tester.click(theme.window_width - edge, middle);
    try testing.expectEqual(.maximize, titled.asked);
}

test "an open list of the language, the script and the screen has its control's name" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    for ([_][]const u8{ "Language", "Chinese script", "Screen" }) |name| {
        for (0..tabs.len) |page| {
            b.page(page);
            b.focus(name) catch continue;
            break;
        } else return error.NoSuchControl;
        b.tester.key(.enter);
        b.tester.settle(0.3);
        for (b.tester.ctx.a11y_items.items) |item| {
            if (item.role == .listbox and std.mem.eql(u8, item.label, name)) break;
        } else return error.NotNamed;
        b.tester.key(.escape);
        b.tester.settle(0.3);
    }
}

test "the button that enlarges says restore on a window that is large" {
    icons.register();
    var titled: Titled = .{ .layout = button_layout.default };
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&titled, Titled.view), .{ .width = theme.window_width, .height = theme.window_height, .scale = 1 });
    defer tester.deinit();
    for ([_]struct { bool, []const u8 }{ .{ false, "Maximize" }, .{ true, "Restore" } }) |case| {
        titled.maximized = case[0];
        tester.settle(0.3);
        tester.frame();
        for (tester.ctx.a11y_items.items) |item| {
            if (std.mem.eql(u8, item.label, case[1])) break;
        } else return error.NotNamed;
    }
}
