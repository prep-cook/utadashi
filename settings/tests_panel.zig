//! The page of the panel: its shape, its width and where it is.

const std = @import("std");
const testing = std.testing;
const tests_connection = @import("tests_connection.zig");
const usual = tests_connection.usual;
const outputs = tests_connection.outputs;
const window = @import("tests_window.zig");
const Bench = window.Bench;
const rows = window.rows;
const left = window.left;
const right = window.right;
const left_switch = window.left_switch;
const right_switch = window.right_switch;
const preferences = @import("preferences");

/// What the program has got while the button is held: previews only, of which the last is `last`.
fn expectPreviews(b: *Bench, last: preferences.Change) !void {
    try b.line.turn();
    var got: ?preferences.Change = null;
    while (b.line.server.next()) |event| {
        defer event.message.deinit();
        const sent = event.message.value.change;
        try testing.expect(!sent.commit);
        try testing.expectEqual(std.meta.activeTag(last), std.meta.activeTag(sent.change));
        got = sent.change;
    }
    try testing.expectEqualDeep(last, got.?);
}

test "a fixed width and the widest one are chosen on the panel's page" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.page(2);
    try testing.expect(b.tester.hasText("80%"));
    b.click(left_switch, 0);
    try b.expectCommit(.{ .fixed_width = true });
    try b.focus("Maximum width");
    b.tester.key(.left);
    try b.expectCommit(.{ .width = 0.79 });
    b.tester.key(.home);
    try b.expectCommit(.{ .width = 0.1 });
    b.tester.key(.end);
    try b.expectCommit(.{ .width = 0.9 });
    // While it is dragged it is previewed, and saved when let go.
    b.tester.down(left, rows[1]);
    b.tester.move(left - 40, rows[1]);
    try expectPreviews(&b, .{ .width = 0.4 });
    b.tester.up();
    b.tester.settle(0.3);
    try b.expectCommit(.{ .width = 0.4 });
}

test "the corners are chosen in percent of the lyric size, on the panel's page" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.page(2);
    try testing.expect(b.tester.hasText("55%"));
    try b.focus("Corners");
    b.tester.key(.right);
    try b.expectCommit(.{ .radius = 0.56 });
    b.tester.key(.end);
    try b.expectCommit(.{ .radius = 1 });
    b.tester.key(.home);
    try b.expectCommit(.{ .radius = 0 });
    // While it is dragged it is previewed, and saved when let go.
    b.tester.down(left - 30, rows[2]);
    b.tester.move(left, rows[2]);
    try expectPreviews(&b, .{ .radius = 0.73 });
    b.tester.up();
    b.tester.settle(0.3);
    try b.expectCommit(.{ .radius = 0.73 });
}

test "each control of the panel's position sends its change" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.page(2);
    b.click(right_switch, 1);
    try b.line.expect(&.{.reset_position});
    try b.focus("Reset position");
    b.tester.key(.enter);
    try b.line.expect(&.{.reset_position});
    b.click(right_switch, 2);
    try b.line.expect(&.{.{ .lock = true }});
    try b.choose(right, 0, "DP-2");
    try b.line.expect(&.{.{ .output = "DP-2" }});
}

test "a screen that goes while its list is open cannot be chosen" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.page(2);
    b.click(right, 0);
    b.tester.key(.down);
    var state = usual;
    state.outputs = outputs[0..1];
    try b.tell(state);
    b.tester.key(.enter);
    try b.line.expect(&.{});
    try testing.expectEqualStrings("DP-1", b.window.choices.shown.output);
}

test "a screen that was chosen and is gone gives way to the one in use" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.page(2);
    try b.choose(right, 0, "DP-2");
    var state = usual;
    state.outputs = outputs[0..1];
    try b.tell(state);
    try testing.expectEqualStrings("DP-1", b.window.choices.shown.output);
    // None is in use: nothing can be chosen, and nothing breaks.
    state.output = "";
    try b.line.turn();
    while (b.line.server.next()) |event| event.message.deinit();
    try b.tell(state);
    b.click(right, 0);
    try b.line.expect(&.{});
}
