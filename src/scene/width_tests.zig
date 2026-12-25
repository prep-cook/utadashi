//! The chosen width of the card: the widest it gets, or the one it keeps.

const std = @import("std");
const tests = @import("tests.zig");
const scenes = @import("scene.zig");

const overlay = @import("overlay");
const types = @import("types");
const paint = @import("paint");
const session = @import("session");

const Scene = scenes.Scene;
const State = scenes.State;
const step = tests.step;
const testing = std.testing;

const wide = "WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW";

fn line(words: []const u8, translation: ?[]const u8) session.View {
    return .{ .lyric = .{ .line = 0, .text = words, .sung = .{ .to = words.len, .fraction = 1 }, .translation = translation } };
}

fn song(title: []const u8, countdown: ?u32) session.View {
    return .{ .song = .{ .title = title, .artist = "an artist", .single = false, .countdown = countdown } };
}

/// Every kind of card, those with long texts first.
const lyrics = 3;
const long_views = [_]session.View{ line(wide, wide), line("short", wide), line(wide, null), song(wide, null), song(wide, 100) };
const short_views = [_]session.View{ line("i", "i"), line("i", null), song("i", null), song("i", 7), .waiting };

fn widthOf(state: State) !u32 {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    return (try step(&scene, state, 0)).?.layout.card.width;
}

test "the card is at most the chosen part of the output, and no wider than its content" {
    var state = tests.paused;
    state.style.width = 0.25;
    for (long_views, 0..) |view, i| {
        state.view = view;
        const width = try widthOf(state);
        // A title is cut at a letter, a little before the end.
        if (i < lyrics) try testing.expectEqual(480, width) else try testing.expect(width <= 480 and width > 420);
    }
    for (short_views) |view| {
        state.view = view;
        try testing.expect(try widthOf(state) < 480);
    }
}

test "a fixed width is every card's, whatever it shows" {
    var state = tests.paused;
    state.style.width = 0.25;
    state.style.fixed_width = true;
    for (long_views ++ short_views) |view| {
        state.view = view;
        try testing.expectEqual(480, try widthOf(state));
    }
    state.context = true;
    state.view = line("i", "i");
    try testing.expectEqual(480, try widthOf(state));
}

test "the widest card is the chosen part of the output, and each step of the choice is another" {
    for ([_]bool{ false, true }) |fixed| {
        var state = tests.paused;
        state.view = line(wide, null);
        state.style.fixed_width = fixed;
        // Of 1920, in whole pixels of an even number.
        for ([_]f32{ 0.86, 0.87, 0.88, 0.89, 0.9 }, [_]u32{ 1650, 1670, 1690, 1708, 1728 }) |width, expected| {
            state.style.width = width;
            try testing.expectEqual(expected, try widthOf(state));
        }
    }
}

test "a tenth of a small output leaves the card room for text, and short content is narrower" {
    var state = tests.paused;
    state.where.area = .{ .width = 640, .height = 480 };
    state.where.anchor = .{ .x = 320, .y = 300 };
    state.style.width = 0.1;
    state.view = line("i", null);
    try testing.expect(try widthOf(state) < 232);
    state.style.fixed_width = true;
    // Two sides' room and four letters of the size 40.
    try testing.expectEqual(232, try widthOf(state));
}

test "a change of the width is there at once, about the card's anchor and within the output" {
    for ([_]f64{ 100, 960 }) |x| {
        var scene: Scene = .init(testing.allocator, .en);
        defer scene.deinit();
        var state = tests.paused;
        state.playing = true;
        state.view = line(wide, null);
        state.where.anchor.x = x;
        state.style.fixed_width = true;
        _ = try step(&scene, state, 0);
        for ([_]f32{ 0.5, 0.1, 0.9 }, [_]u32{ 960, 232, 1728 }, 1..) |width, expected, i| {
            state.style.width = width;
            const frame = (try step(&scene, state, @floatFromInt(1000 * i))).?;
            try testing.expectEqual(1, frame.panel.change);
            try testing.expect(!frame.animate);
            const card = frame.layout.card;
            try testing.expectEqual(expected, card.width);
            const middle = frame.layout.surface.x + card.center().x;
            const half = @as(f64, @floatFromInt(card.width)) / 2;
            try testing.expectApproxEqAbs(std.math.clamp(x, half, 1920 - half), middle, 1);
            // No other place is to be kept: the saved anchor stays.
            try testing.expectEqual(null, frame.layout.place);
        }
    }
}

test "the card is the one the painter gives for that output, which the preview asks too" {
    var painter: paint.Painter = .init();
    defer painter.deinit();
    for ([_]bool{ false, true }) |fixed| {
        for ([_]u32{ 1280, 1920, 4096 }) |output| {
            for ([_]f32{ 16, 40, 96 }) |size| {
                for ([_]f32{ 0.1, 0.24, 0.9 }) |width| {
                    var state = tests.paused;
                    state.where.area = .{ .width = output, .height = 1152 };
                    state.style = .{ .size = size, .width = width, .fixed_width = fixed };
                    state.view = line(wide, "i");
                    var scene: Scene = .init(testing.allocator, .en);
                    defer scene.deinit();
                    const card = (try step(&scene, state, 0)).?.layout.card;
                    var panel: types.Panel = .{ .content = .{ .lyric = .{ .text = wide, .sung = .{ .to = wide.len, .fraction = 1 }, .translation = "i" } }, .style = state.style };
                    const expected = painter.prepareOn(&panel, output).card;
                    try testing.expectEqual(expected.width, card.width);
                    try testing.expectEqual(expected.height, card.height);
                }
            }
        }
    }
}

test "the bar of a card narrower than it is reached from the card" {
    for ([_]f64{ 20, 640, 1260 }) |x| {
        var state = tests.paused;
        state.where.area = .{ .width = 1280, .height = 720 };
        state.where.anchor = .{ .x = x, .y = 500 };
        state.style.width = 0.1;
        state.style.fixed_width = true;
        var scene = try tests.hovering(state);
        defer scene.deinit();
        const last = scene.last.?;
        try testing.expect(@as(f64, @floatFromInt(last.layout.card.width)) < last.spots.bar.width);
        const reach = last.layout.input[1].?;
        const card = last.layout.card;
        // No gap between the two, up or down, and they stand over one another.
        try testing.expect(reach.y + @as(i32, @intCast(reach.height)) >= card.y and card.y + @as(i32, @intCast(card.height)) >= reach.y);
        try testing.expect(reach.x < card.x + @as(i32, @intCast(card.width)) and card.x < reach.x + @as(i32, @intCast(reach.width)));
        for (std.enums.values(types.Button)) |which| {
            scene.pointerAt(tests.buttonCenter(&scene, which));
            _ = try step(&scene, state, 3000);
            try testing.expect(scene.last.?.panel.hovered);
        }
    }
}
