//! The row of the overall timing: what its buttons send, and its room in each language.

const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const link = @import("link");
const preferences = @import("preferences");
const strings = @import("strings.zig");
const theme = @import("theme.zig");
const usual = @import("tests_connection.zig").usual;
const window_tests = @import("tests_window.zig");
const Bench = window_tests.Bench;

const names = [_]strings.Key{ .shift_later, .shift_earlier, .shift_reset };

/// What a screen reader is told of the button `name`, and where it is.
fn button(b: *Bench, name: strings.Key) !struct { enabled: bool, rect: ui.Rect } {
    const label = strings.get(b.window.language(), name);
    for (b.tester.ctx.a11y_items.items) |item| {
        if (item.role != .button or !std.mem.eql(u8, item.label, label)) continue;
        return .{ .enabled = item.enabled, .rect = b.tester.ctx.nodes.items[item.node_index].rect };
    }
    return error.NoSuchControl;
}

fn press(b: *Bench, name: strings.Key) !void {
    const rect = (try button(b, name)).rect;
    b.tester.click(rect.x + rect.w / 2, rect.y + rect.h / 2);
    b.tester.settle(0.3);
}

fn expectEnabled(b: *Bench, later: bool, earlier: bool, reset: bool) !void {
    for (names, [_]bool{ later, earlier, reset }) |name, enabled| {
        try testing.expectEqual(enabled, (try button(b, name)).enabled);
    }
}

test "each press of the overall timing sends one change, later below and earlier above" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.page(1);
    try expectEnabled(&b, true, true, false);
    try press(&b, .shift_reset);
    try b.line.expect(&.{});
    try press(&b, .shift_earlier);
    try b.expectCommit(.{ .overall_shift = 100 });
    try testing.expect(b.tester.hasText("0.1 s earlier"));
    try press(&b, .shift_later);
    try b.expectCommit(.{ .overall_shift = 0 });
    try testing.expect(b.tester.hasText("0 s"));
    try press(&b, .shift_later);
    try b.expectCommit(.{ .overall_shift = -100 });
    try testing.expect(b.tester.hasText("0.1 s later"));
    try press(&b, .shift_reset);
    try b.expectCommit(.{ .overall_shift = 0 });
    try expectEnabled(&b, true, true, false);
}

test "the overall timing stops at both ends, and the keyboard stays on a button that works" {
    var b: Bench = undefined;
    var state = usual;
    state.settings.overall_shift = 4950;
    try b.init(state);
    defer b.deinit();
    b.page(1);
    try b.focus("Lyrics earlier by 0.1 s");
    b.tester.key(.enter);
    try b.expectCommit(.{ .overall_shift = 5000 });
    b.tester.settle(0.3);
    try expectEnabled(&b, true, false, true);
    // The keyboard went from "earlier" to "later".
    b.tester.key(.enter);
    try b.expectCommit(.{ .overall_shift = 4900 });
    b.tester.settle(0.3);
    b.tester.key(.tab);
    b.tester.key(.enter);
    try b.expectCommit(.{ .overall_shift = 5000 });
    b.tester.settle(0.3);
    try press(&b, .shift_earlier);
    try b.line.expect(&.{});
    state.settings.overall_shift = -5000;
    try b.tell(state);
    b.tester.settle(0.3);
    try expectEnabled(&b, false, true, true);
    try press(&b, .shift_later);
    try b.line.expect(&.{});
    try b.focus("Reset overall timing");
    b.tester.key(.enter);
    try b.expectCommit(.{ .overall_shift = 0 });
    b.tester.settle(0.3);
    b.tester.key(.enter);
    // Reset is off now: the next press is one of "later".
    try b.expectCommit(.{ .overall_shift = -100 });
}

test "the overall timing fits in every language, and its buttons stay where they are" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.page(1);
    const cases = [_]struct { preferences.Language, [4][]const u8 }{
        .{ .en, .{ "Overall timing", "For every song", "5.0 s earlier", "5.0 s later" } },
        .{ .zh_tw, .{ "整體時間", "套用到每首歌", "提前 5.0 秒", "延後 5.0 秒" } },
        .{ .zh_cn, .{ "整体时间", "应用到每首歌", "提前 5.0 秒", "延后 5.0 秒" } },
    };
    for (cases) |case| {
        var state: link.State = usual;
        state.settings.language = case[0];
        var places: ?[3]ui.Rect = null;
        for ([_]i32{ 0, 5000, -5000 }, [_]?[]const u8{ null, case[1][2], case[1][3] }) |shift, said| {
            state.settings.overall_shift = shift;
            try b.tell(state);
            b.tester.settle(0.3);
            const now = [3]ui.Rect{ (try button(&b, names[0])).rect, (try button(&b, names[1])).rect, (try button(&b, names[2])).rect };
            if (places) |before| try testing.expectEqualDeep(before, now) else places = now;
            // One line each, left of the buttons.
            for (case[1][0..2]) |words| {
                const found = b.tester.findText(words).?;
                try testing.expect(found.h <= theme.body.line);
                try testing.expect(found.x + found.w <= now[0].x);
            }
            if (said) |words| {
                const value = b.tester.findText(words).?;
                try testing.expect(value.x >= now[0].x + now[0].w and value.x + value.w <= now[1].x);
            }
            // The row is no higher than the others, and ends inside its panel.
            try testing.expect(now[2].x + now[2].w < theme.window_width / 2);
        }
    }
    try b.line.expect(&.{});
}
