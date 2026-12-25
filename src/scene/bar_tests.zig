//! The buttons for the size and the menu, and the label of the button under the pointer.

const std = @import("std");
const types = @import("types");
const text = @import("text");
const session = @import("session");
const paint = @import("paint");
const overlay = @import("overlay");
const scenes = @import("scene.zig");
const tests = @import("tests.zig");
const Scene = scenes.Scene;
const State = scenes.State;
const Frame = scenes.Frame;

const testing = std.testing;
const paused = tests.paused;

/// A label's pane, or another part of a picture, on the output.
fn onOutput(frame: Frame, part: anytype) paint.Rect {
    return .{ .x = @as(f64, @floatCast(part.x)) + frame.spots.surface.x, .y = @as(f64, @floatCast(part.y)) + frame.spots.surface.y, .width = part.width, .height = part.height };
}

fn labelOf(frame: Frame) paint.Rect {
    const label = frame.label.?;
    return onOutput(frame, paint.Rect{ .x = @floatFromInt(label.x), .y = @floatFromInt(label.y), .width = @floatFromInt(label.size.width), .height = @floatFromInt(label.size.height) });
}

fn buttonOf(frame: Frame, which: types.Button) paint.Rect {
    return onOutput(frame, paint.buttons(frame.panel, frame.spots).get(which).?);
}

fn apart(a: paint.Rect, b: paint.Rect) bool {
    return a.x >= b.x + b.width or b.x >= a.x + a.width or a.y >= b.y + b.height or b.y >= a.y + a.height;
}

/// The panel as `main` has it: a size takes effect with its notice, and a place a picture brings is kept.
const Panel = struct {
    scene: Scene,
    state: State,
    now: f64 = 5000,

    /// With the pointer on `which`.
    fn init(state: State, which: types.Button) !Panel {
        var self: Panel = .{ .scene = try tests.hovering(state), .state = state };
        self.scene.pointerAt(tests.buttonCenter(&self.scene, which));
        _ = try self.draw();
        return self;
    }

    fn draw(self: *Panel) !?Frame {
        self.now += 100;
        const frame = try tests.step(&self.scene, self.state, self.now) orelse return null;
        if (frame.layout.place) |place| {
            // As a fraction, the way it is saved.
            const area = self.state.where.area;
            const saved: types.Placement = .{ .x = @floatCast(place.x / @as(f64, @floatFromInt(area.width))), .y = @floatCast(place.y / @as(f64, @floatFromInt(area.height))) };
            self.state.where.anchor = .{ .x = @as(f64, saved.x) * @as(f64, @floatFromInt(area.width)), .y = @as(f64, saved.y) * @as(f64, @floatFromInt(area.height)) };
        }
        return frame;
    }

    /// A click where the pointer is. What it asks for is done, when it is for a size.
    fn press(self: *Panel) !?scenes.Action {
        const action = tests.click(&self.scene, self.scene.pointer.?);
        const step: i32 = if (action) |asked| switch (asked) {
            .button => |which| switch (which) {
                .smaller => -1,
                .larger => 1,
                else => 0,
            },
            else => 0,
        } else 0;
        if (step != 0) {
            var current: session.Session = .init(testing.allocator);
            defer current.deinit();
            const size = current.resize(self.state.style.size, step, false, 0).?;
            if (size != self.state.style.size) self.scene.resizedByBar(size);
            self.state.style.size = size;
            self.state.notice = .{ .size = size };
        }
        _ = try self.draw();
        return action;
    }

    fn shown(self: *const Panel) Frame {
        return self.scene.last.?;
    }
};

test "each button of the bar asks for itself" {
    for (std.enums.values(types.Button)) |which| {
        var scene = try tests.hovering(paused);
        defer scene.deinit();
        try testing.expectEqual(scenes.Action{ .button = which }, tests.click(&scene, tests.buttonCenter(&scene, which)).?);
    }
}

test "ten presses of a size button with a still pointer are all on it, and the card grows away from the bar" {
    // Above the card and under it, whose top is near the top of the output.
    for ([_]f64{ 540, 500, 120 }) |y| for ([_]types.Button{ .larger, .smaller }) |which| {
        var state = paused;
        state.where.anchor.y = y;
        state.where.anchor.x = 900.3;
        var panel: Panel = try .init(state, which);
        defer panel.scene.deinit();
        const before = panel.shown();
        const under = before.spots.bar.y > before.spots.card.y;
        const button = buttonOf(before, which);
        const card = onOutput(before, before.spots.card);
        for (0..10) |_| {
            try testing.expectEqual(scenes.Action{ .button = which }, (try panel.press()).?);
            const after = panel.shown();
            try testing.expectEqual(which, after.panel.pointed.?.button);
            const now = onOutput(after, after.spots.card);
            // Only the top of the output takes the bar along, once a card above it has got there.
            if (now.y == 0) break;
            try testing.expectEqual(button, buttonOf(after, which));
            try testing.expectEqual(card.x + card.width / 2, now.x + now.width / 2);
            if (under) try testing.expectEqual(card.y + card.height, now.y + now.height) else try testing.expectEqual(card.y, now.y);
        } else try testing.expectEqual(@as(f32, if (which == .larger) 60 else 20), panel.state.style.size);
    };
}

test "the wheel after a button keeps the centre again" {
    var state = paused;
    state.where.anchor.y = 540;
    var panel: Panel = try .init(state, .larger);
    defer panel.scene.deinit();
    _ = try panel.press();
    const card = onOutput(panel.shown(), panel.shown().spots.card);
    panel.state.style.size += 10;
    _ = try panel.draw();
    const after = onOutput(panel.shown(), panel.shown().spots.card);
    try testing.expect(after.y < card.y - 2);
    try testing.expectApproxEqAbs(card.y + card.height / 2, after.y + after.height / 2, 1);
}

test "the wheel before the picture of a button keeps the centre that the button gave" {
    var state = paused;
    state.where.anchor.y = 500;
    // With a picture between the two, and without.
    var centers: [2]f64 = undefined;
    for ([_]bool{ true, false }, &centers) |drawn, *center| {
        var panel: Panel = try .init(state, .larger);
        defer panel.scene.deinit();
        if (drawn) _ = try panel.press() else {
            panel.state.style.size += 2;
            panel.scene.resizedByBar(panel.state.style.size);
        }
        panel.state.style.size += 8;
        _ = try panel.draw();
        const card = onOutput(panel.shown(), panel.shown().spots.card);
        center.* = card.y + card.height / 2;
    }
    try testing.expectApproxEqAbs(centers[0], centers[1], 1);
}

test "a drag that begins before the picture of a button takes the panel along" {
    var state = paused;
    state.where.anchor.y = 500;
    var panel: Panel = try .init(state, .larger);
    defer panel.scene.deinit();
    panel.state.style.size += 2;
    panel.scene.resizedByBar(panel.state.style.size);
    try testing.expectEqual(scenes.Action.drag, panel.scene.button(panel.shown().layout.card.center(), overlay.left_button, true).?);
    panel.state.where.anchor = .{ .x = 600, .y = 300 };
    _ = try panel.draw();
    const card = onOutput(panel.shown(), panel.shown().spots.card);
    try testing.expectApproxEqAbs(300, card.y + card.height / 2, 1);
}

test "a button keeps the middle of a card that a side of the output holds, and the bar where it is" {
    var state = paused;
    state.view = .{ .lyric = .{ .line = 0, .text = "a line that is far wider than the bar, so that a side holds its card", .sung = .{}, .translation = null } };
    state.where.anchor = .{ .x = 250, .y = 500 };
    var panel: Panel = try .init(state, .smaller);
    defer panel.scene.deinit();
    const before = onOutput(panel.shown(), panel.shown().spots.card);
    try testing.expectEqual(0, before.x);
    const button = buttonOf(panel.shown(), .smaller);
    for (0..5) |_| {
        _ = try panel.press();
        const card = onOutput(panel.shown(), panel.shown().spots.card);
        try testing.expectApproxEqAbs(before.x + before.width / 2, card.x + card.width / 2, 1);
        try testing.expectEqual(button, buttonOf(panel.shown(), .smaller));
    }
}

test "held by a side of the output the card has the bar over its middle, also when dragged further" {
    const words = "a line much longer than the other ones, so that the card is far wider than the bar";
    for ([_]bool{ false, true }) |dragging| for ([_]f64{ -300, 0, 200, 1700, 1920, 2300 }) |x| {
        var state = paused;
        state.view = .{ .lyric = .{ .line = 0, .text = words, .sung = .{}, .translation = null } };
        state.where.anchor.x = x;
        state.dragging = dragging;
        var scene = try tests.hovering(state);
        defer scene.deinit();
        // Dragged by the bar itself, it does not stay behind.
        const bar = scene.last.?.spots.bar;
        if (dragging) scene.pointerAt(.{ .x = bar.x + 1, .y = bar.y + bar.height / 2 });
        // To the other side, or to where the same side holds it.
        state.where.anchor.x = if (dragging) 1920 - x else if (x < 960) x - 40 else x + 40;
        const frame = try tests.step(&scene, state, 3000) orelse scene.last.?;
        try testing.expect(frame.layout.surface.x + frame.layout.card.x == 0 or frame.layout.surface.x + frame.layout.card.x + @as(i32, @intCast(frame.layout.card.width)) == 1920);
        try testing.expectApproxEqAbs(frame.layout.card.center().x, frame.blur()[1].rect.center().x, 1);
    };
}

test "at a side of the output the bar stays under the pointer too" {
    for ([_]f64{ 60, 1800 }) |x| {
        var state = paused;
        state.where.anchor.x = x;
        state.where.anchor.y = 500;
        var panel: Panel = try .init(state, .larger);
        defer panel.scene.deinit();
        const button = buttonOf(panel.shown(), .larger);
        for (0..10) |_| {
            _ = try panel.press();
            try testing.expectEqual(button, buttonOf(panel.shown(), .larger));
        }
    }
}

test "a bar under the card stays there as the card gets smaller, until it is gone or the panel is dragged" {
    var state = paused;
    state.style.size = 60;
    state.where.anchor.y = 150;
    for ([_]bool{ true, false }) |leaves| {
        var panel: Panel = try .init(state, .smaller);
        defer panel.scene.deinit();
        try testing.expect(panel.shown().spots.bar.y > panel.shown().spots.card.y);
        for (0..10) |_| _ = try panel.press();
        // There is room above by now.
        try testing.expect(onOutput(panel.shown(), panel.shown().spots.card).y > 100);
        try testing.expect(panel.shown().spots.bar.y > panel.shown().spots.card.y);
        if (leaves) panel.scene.pointerLeft() else {
            const card = panel.shown().layout.card.center();
            try testing.expectEqual(scenes.Action.drag, panel.scene.button(card, overlay.left_button, true).?);
        }
        for (0..3) |_| _ = try panel.draw();
        try testing.expect(panel.shown().spots.bar.y < panel.shown().spots.card.y);
        try testing.expectEqual(null, try panel.draw());
    }
}

test "a press at the limit changes nothing, and the wheel after it keeps the centre" {
    for ([_]struct { f32, types.Button }{ .{ types.Style.size_max, .larger }, .{ types.Style.size_min, .smaller } }) |case| {
        var state = paused;
        state.style.size = case[0];
        state.where.anchor.y = 540;
        var panel: Panel = try .init(state, case[1]);
        defer panel.scene.deinit();
        const card = onOutput(panel.shown(), panel.shown().spots.card);
        _ = try panel.press();
        try testing.expectEqual(case[0], panel.state.style.size);
        try testing.expectEqual(card.y, onOutput(panel.shown(), panel.shown().spots.card).y);
        panel.state.style.size = 40;
        _ = try panel.draw();
        const after = onOutput(panel.shown(), panel.shown().spots.card);
        try testing.expectApproxEqAbs(card.y + card.height / 2, after.y + after.height / 2, 1);
    }
}

test "in every language and corner a label is whole, centred on its button where it can be, and covers no lyric" {
    const area: types.Size = .{ .width = 1000, .height = 856 };
    for (std.enums.values(text.Language)) |language| for ([_]f64{ 0, 500, 1000 }) |x| for ([_]f64{ 0, 105, 125, 736, 856 }) |y| {
        var state = paused;
        state.where = .{ .anchor = .{ .x = x, .y = y }, .area = area };
        var scene = try tests.hovering(state);
        defer scene.deinit();
        scene.setLanguage(language);
        for (std.enums.values(types.Button), 0..) |which, i| {
            scene.pointerAt(tests.buttonCenter(&scene, which));
            const frame = try tests.tick(&scene, state, @floatFromInt(3000 + i));
            const label = labelOf(frame);
            const button = buttonOf(frame, which);
            const words: paint.Label = .{ .text = frame.label.?.text, .language = language.tag() };
            try testing.expectEqual(words.size(), frame.label.?.size);
            try testing.expect(label.x >= 0 and label.x + label.width <= 1000 and label.y >= 0 and label.y + label.height <= 856);
            try testing.expect(apart(label, onOutput(frame, frame.spots.card)) and apart(label, onOutput(frame, frame.spots.bar)));
            if (label.x > 0 and label.x + label.width < 1000) try testing.expectEqual(button.x + button.width / 2, label.x + label.width / 2);
        }
    };
}

test "with room for bar and label on neither side the label covers the card and not the button" {
    var state = paused;
    state.where = .{ .anchor = .{ .x = 500, .y = 100 }, .area = .{ .width = 1000, .height = 200 } };
    var panel: Panel = try .init(state, .larger);
    defer panel.scene.deinit();
    const frame = panel.shown();
    try testing.expect(frame.spots.bar.y < frame.spots.card.y);
    const label = labelOf(frame);
    try testing.expect(label.y >= 0 and label.y + label.height <= 200);
    try testing.expect(apart(label, onOutput(frame, frame.spots.bar)));
}

test "a label comes with the light of its button and goes with it, in one picture each and with nothing moved" {
    var scene = try tests.hovering(paused);
    defer scene.deinit();
    const before = scene.last.?;
    try testing.expectEqual(null, before.label);
    var now: f64 = 3000;
    for ([_]types.Button{ .search, .lock, .larger, .quit }) |which| {
        scene.pointerAt(tests.buttonCenter(&scene, which));
        now += 100;
        const frame = try tests.tick(&scene, paused, now);
        try testing.expectEqual(which, frame.panel.pointed.?.button);
        try testing.expect(frame.label != null and !frame.animate);
        try testing.expectEqual(before.layout, frame.layout);
        try testing.expectEqual(null, try tests.step(&scene, paused, now + 50));
    }
    scene.pointerAt(before.layout.card.center());
    try testing.expectEqual(null, (try tests.tick(&scene, paused, 4000)).label);
    scene.pointerAt(tests.buttonCenter(&scene, .quit));
    _ = try tests.tick(&scene, paused, 4100);
    scene.pointerLeft();
    try testing.expectEqual(null, (try tests.tick(&scene, paused, 4200)).label);
}

test "a label is the same picture while a line is sung, and another in another theme or language" {
    var state = paused;
    state.playing = true;
    var scene = try tests.hovering(state);
    defer scene.deinit();
    scene.pointerAt(tests.buttonCenter(&scene, .more));
    const spot = (try tests.tick(&scene, state, 3000)).label.?.spot();
    state.view.lyric.sung.fraction = 0.6;
    try testing.expectEqual(spot, (try tests.tick(&scene, state, 3016)).label.?.spot());
    state.playing = false;
    _ = try tests.tick(&scene, state, 3032);
    state.dark = false;
    const light = (try tests.tick(&scene, state, 3048)).label.?.spot();
    try testing.expect(light.look != spot.look);
    scene.setLanguage(.zh_tw);
    try testing.expect((try tests.tick(&scene, state, 3064)).label.?.spot().look != light.look);
}

test "the label of the lock says what it does now" {
    for ([_]bool{ false, true }) |locked| {
        var state = paused;
        state.locked = locked;
        var scene: Scene = .init(testing.allocator, .zh_tw);
        defer scene.deinit();
        _ = try tests.step(&scene, state, 0);
        if (!locked) {
            scene.pointerAt(scene.last.?.layout.card.center());
            _ = try tests.step(&scene, state, 100);
            _ = try tests.step(&scene, state, 1000);
        }
        scene.pointerAt(tests.buttonCenter(&scene, .lock));
        try testing.expectEqualStrings(if (locked) "解除鎖定" else "鎖定", (try tests.tick(&scene, state, 2000)).label.?.text);
    }
}

test "there is no label while the panel is dragged, nor with a menu open" {
    for ([_]enum { drag, menu }{ .drag, .menu }) |what| {
        var panel: Panel = try .init(paused, .larger);
        defer panel.scene.deinit();
        try testing.expect(panel.shown().label != null);
        if (what == .drag) panel.state.dragging = true else panel.state.menu = true;
        try testing.expectEqual(null, (try panel.draw()).?.label);
        try testing.expectEqual(null, try panel.draw());
        panel.state.dragging = false;
        panel.state.menu = false;
        try testing.expect((try panel.draw()).?.label != null);
    }
}

test "the menu of the bar opens beside it, away from the lyrics, at its button" {
    for ([_]f64{ 540, 0 }) |y| {
        var state = paused;
        state.where.anchor.y = y;
        var panel: Panel = try .init(state, .more);
        defer panel.scene.deinit();
        try testing.expectEqual(scenes.Action{ .button = .more }, tests.click(&panel.scene, panel.scene.pointer.?).?);
        const from = panel.scene.besideBar().?;
        const spots = panel.shown().spots;
        try testing.expectEqual(tests.buttonCenter(&panel.scene, .more).x - paint.button_size / 2.0, from.at.x);
        // 8 from the bar on either side.
        try testing.expectEqual(spots.bar.y - 8, from.at.y);
        try testing.expectEqual(38 + 16, from.beside.?.height);
        try testing.expectEqual(y != 0, from.beside.?.up);
        // The second press closes the menu before it gets here, and its release opens none.
        panel.state.menu = true;
        _ = try panel.draw();
        try testing.expectEqual(null, panel.scene.button(panel.scene.pointer.?, overlay.left_button, false));
    }
}

test "unlocking lights and names the button that comes under the pointer, in the same picture" {
    var state = paused;
    state.locked = true;
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try tests.step(&scene, state, 0);
    scene.pointerAt(tests.buttonCenter(&scene, .lock));
    _ = try tests.tick(&scene, state, 100);
    try testing.expectEqual(scenes.Action{ .button = .lock }, tests.click(&scene, scene.pointer.?).?);
    state.locked = false;
    const frame = try tests.tick(&scene, state, 200);
    try testing.expectEqual(types.Button.earlier, frame.panel.pointed.?.button);
    const label = labelOf(frame);
    const button = buttonOf(frame, .earlier);
    try testing.expectEqual(button.x + button.width / 2, label.x + label.width / 2);
}

test "the menu opens from a bar that is still fading out" {
    var panel: Panel = try .init(paused, .more);
    defer panel.scene.deinit();
    const at = panel.scene.pointer.?;
    panel.scene.pointerLeft();
    _ = try tests.tick(&panel.scene, panel.state, panel.now);
    const fading = try tests.tick(&panel.scene, panel.state, panel.now + 50);
    try testing.expect(fading.panel.bar.? > 0 and !fading.panel.hovered);
    panel.scene.pointerAt(at);
    try testing.expectEqual(scenes.Action{ .button = .more }, tests.click(&panel.scene, at).?);
    try testing.expect(panel.scene.besideBar() != null);
}
