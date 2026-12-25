//! The panel with the previous and the next line, as `main` drives it.

const std = @import("std");
const types = @import("types");
const session = @import("session");
const overlay = @import("overlay");
const tests = @import("tests.zig");
const scenes = @import("scene.zig");

const Scene = scenes.Scene;
const State = scenes.State;
const step = tests.step;
const testing = std.testing;

const screen: types.Size = .{ .width = 1920, .height = 1080 };
const middle: overlay.Place = .{ .anchor = .{ .x = 960, .y = 600 }, .area = screen };

fn singing(translation: ?[]const u8, next: []const u8) session.View {
    const words = "the line being sung";
    return .{ .lyric = .{ .line = 1, .text = words, .sung = .{ .to = words.len, .fraction = 1 }, .translation = translation, .previous = "the line before", .next = next } };
}

const shown: State = .{ .view = singing("its translation", "the line after"), .context = true, .where = middle };

test "the neighbours come with the line, and a notice empties their rows in the same card" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const frame = (try step(&scene, shown, 0)).?;
    try testing.expectEqualStrings("the line before", frame.panel.context.?.previous);
    try testing.expectEqualStrings("the line after", frame.panel.context.?.next);
    // The blur and the pointer take the card as tall as it is.
    try testing.expectEqualDeep(frame.layout.card, frame.blur()[0].rect);
    try testing.expectEqualDeep(frame.layout.card, frame.layout.input[0].?);
    // Another neighbour alone is drawn too.
    var state = shown;
    state.view = singing("its translation", "another");
    try testing.expectEqualStrings("another", (try step(&scene, state, 1)).?.panel.context.?.next);
    state.notice = .{ .adjustment = -200 };
    const noticed = (try step(&scene, state, 2)).?;
    try testing.expectEqualDeep(types.Panel.Context{}, noticed.panel.context.?);
    try testing.expectEqual(frame.layout.card.height, noticed.layout.card.height);
    state.notice = null;
    state.context = false;
    try testing.expectEqual(null, (try step(&scene, state, 3)).?.panel.context);
}

test "a break, a lookup and waiting keep the height of the lyric card" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = shown;
    const height = (try step(&scene, state, 0)).?.layout.card.height;
    for ([_]session.View{
        .{ .song = .{ .title = "t", .artist = "a", .countdown = 7 } },
        .{ .searching = .{ .title = "t", .artist = "a" } },
        .{ .no_lyrics = .{ .title = "t", .artist = "a" } },
        .waiting,
    }) |view| {
        state.view = view;
        const frame = (try step(&scene, state, 1)).?;
        try testing.expectEqual(height, frame.layout.card.height);
        try testing.expectEqualDeep(types.Panel.Context{}, frame.panel.context.?);
    }
    state.view = singing(null, "after");
    const single = (try step(&scene, state, 2)).?.layout.card.height;
    state.view = .{ .song = .{ .title = "t", .artist = "a", .countdown = 7, .single = true } };
    try testing.expectEqual(single, (try step(&scene, state, 3)).?.layout.card.height);
}

test "waiting without context rows keeps the height of the lyric card, translations shown or not" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = shown;
    state.context = false;
    for ([_]?[]const u8{ "a translation", null }, 0..) |translation, index| {
        state.translation = translation != null;
        state.view = singing(translation, "after");
        const at: f64 = @floatFromInt(index * 1000);
        const height = (try step(&scene, state, at)).?.layout.card.height;
        state.view = .waiting;
        try testing.expectEqual(height, (try step(&scene, state, at + 1)).?.layout.card.height);
        // Turning the wheel says the size in the same card.
        state.notice = .{ .size = 40 };
        try testing.expectEqual(height, (try step(&scene, state, at + 2)).?.layout.card.height);
        state.notice = null;
    }
}

test "an output that cannot hold the rows and the bar shows the card without them" {
    var state = shown;
    state.style.size = 96;
    state.where = .{ .anchor = .{ .x = 640, .y = 620 }, .area = .{ .width = 1280, .height = 720 } };
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const fits = (try step(&scene, state, 0)).?;
    try testing.expect(fits.panel.context != null);
    try testing.expect(fits.layout.card.height + 46 <= 720);
    state.where = .{ .anchor = .{ .x = 640, .y = 200 }, .area = .{ .width = 1280, .height = 400 } };
    state.surface = null;
    scene.redraw();
    const low = (try step(&scene, state, 1)).?;
    try testing.expectEqual(null, low.panel.context);
    state.context = false;
    scene.redraw();
    try testing.expectEqual((try step(&scene, state, 2)).?.layout.card.height, low.layout.card.height);
}

test "the rows a person asks for are there at once, and the panel keeps its place" {
    for ([_]struct { context: bool, translation: bool }{
        .{ .context = true, .translation = true },
        .{ .context = false, .translation = false },
    }) |case| {
        var state: State = .{ .view = singing("its translation", "after"), .playing = true, .where = middle };
        // Held on the output by its lower side.
        state.where.anchor.y = screen.height;
        var scene: Scene = .init(testing.allocator, .en);
        defer scene.deinit();
        const before = (try step(&scene, state, 0)).?;
        state.context = case.context;
        state.translation = case.translation;
        if (!case.translation) state.view = singing(null, "after");
        scene.redraw();
        const after = (try step(&scene, state, 1000)).?;
        try testing.expectEqual(1, after.panel.change);
        try testing.expect(after.layout.card.height != before.layout.card.height);
        // What was seen in the middle stays there, or as near as the output lets it.
        const place = after.layout.place.?;
        const centre = after.layout.card.center();
        try testing.expectApproxEqAbs(centre.y + @as(f64, @floatFromInt(after.layout.surface.y)), place.y, 1);
    }
}

test "a change of rows ends a line change that was under way" {
    var state: State = .{ .view = singing(null, "after"), .playing = true, .where = middle };
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, state, 0);
    state.view.lyric.line = 2;
    try testing.expectEqual(0, (try step(&scene, state, 1000)).?.panel.change);
    state.context = true;
    scene.redraw();
    try testing.expectEqual(1, (try step(&scene, state, 1050)).?.panel.change);
}

/// A card of four rows at the largest size is 429 high, and the bar with its gap 46.
fn largest(height: u32, y: f64) State {
    var state = shown;
    state.style.size = 96;
    state.where = .{ .anchor = .{ .x = 640, .y = y }, .area = .{ .width = 1280, .height = height } };
    return state;
}

test "the rows are kept only where the bar has room above or below the card as it stands" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    // 26 above and below a card in the middle, though the output holds it and the bar.
    var state = largest(480, 240);
    try testing.expectEqual(null, (try step(&scene, state, 0)).?.panel.context);
    // At the top the bar goes under the card.
    state.where.anchor.y = 0;
    const top = (try step(&scene, state, 1)).?;
    try testing.expect(top.panel.context != null);
    try testing.expect(top.spots.bar.y > top.spots.card.y);
}

test "a line change under way ends when the rows no longer fit" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = largest(720, 620);
    state.playing = true;
    _ = try step(&scene, state, 0);
    state.view.lyric.line = 2;
    try testing.expectEqual(0, (try step(&scene, state, 1000)).?.panel.change);
    // Another output, where the surface has not been yet.
    state.where = largest(400, 200).where;
    const low = (try scene.compose(state, 1050)).?;
    try testing.expectEqual(1, low.panel.change);
    try testing.expectEqual(null, low.spots.leaving);
    try testing.expect(low.layout.card.height <= 400);
}

test "a neighbour that is not shown changes nothing" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = largest(400, 200);
    state.playing = true;
    _ = try step(&scene, state, 0);
    state.view = singing("its translation", "another");
    try testing.expectEqual(null, try step(&scene, state, 1000));
}

test "while a size is tried out lines still cross over, and dropping the tried rows does not" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = shown;
    state.playing = true;
    state.context = false;
    _ = try step(&scene, state, 0);
    state.context = true;
    state.trying = true;
    state.style.size += 4;
    scene.redraw();
    try testing.expectEqual(1, (try step(&scene, state, 1000)).?.panel.change);
    state.view.lyric.line = 2;
    try testing.expectEqual(0, (try step(&scene, state, 2000)).?.panel.change);
    state.context = false;
    state.trying = false;
    state.style.size -= 4;
    scene.redraw();
    try testing.expectEqual(1, (try step(&scene, state, 3000)).?.panel.change);
}
