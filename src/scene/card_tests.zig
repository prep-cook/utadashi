//! Where the card stands and how wide it is, from one picture to the next.

const std = @import("std");
const tests = @import("tests.zig");
const scenes = @import("scene.zig");

const overlay = @import("overlay");
const session = @import("session");

const Scene = scenes.Scene;
const State = scenes.State;
const step = tests.step;
const testing = std.testing;

test "a name too long for the card loses the same letters whatever number is counted" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const name: [80]u8 = @splat('W');
    var state: State = .{
        .where = .{ .area = .{ .width = 1200, .height = 1080 }, .anchor = .{ .x = 600, .y = 900 } },
        .view = .{ .song = .{ .title = &name, .artist = "", .single = true, .countdown = 100 } },
    };
    const first = (try step(&scene, state, 0)).?;
    for ([_]u32{ 11, 10, 9, 1 }, 1..) |seconds, i| {
        state.view.song.countdown = seconds;
        const next = (try step(&scene, state, @floatFromInt(1000 * i))).?;
        try testing.expectEqualDeep(first.layout, next.layout);
    }
}

const area = tests.paused.where.area;

fn sung(words: []const u8) session.View {
    return .{ .lyric = .{ .line = 0, .text = words, .sung = .{ .to = words.len, .fraction = 1 } } };
}

/// The same rectangle of `frame`'s surface on the output.
fn onOutput(frame: scenes.Frame, rect: overlay.Rect) overlay.Rect {
    return .{ .x = frame.layout.surface.x + rect.x, .y = frame.layout.surface.y + rect.y, .width = rect.width, .height = rect.height };
}

fn right(rect: overlay.Rect) i32 {
    return rect.x + @as(i32, @intCast(rect.width));
}

/// Where the glass begins and ends on the output, half way down the card.
fn painted(scene: *Scene, frame: scenes.Frame) ![2]i32 {
    const canvas = try tests.canvasFor(frame);
    defer testing.allocator.free(canvas.pixels);
    scene.draw(canvas, frame);
    const line = @as(usize, @intCast(frame.layout.card.y)) + frame.layout.card.height / 2;
    var first: ?i32 = null;
    var last: i32 = 0;
    for (std.mem.bytesAsSlice(u32, canvas.pixels)[line * canvas.width ..][0..canvas.width], 0..) |pixel, i| {
        // Thicker than the shadow around the card.
        if (pixel >> 24 < 150) continue;
        last = frame.layout.surface.x + @as(i32, @intCast(i)) + 1;
        if (first == null) first = last - 1;
    }
    return .{ first.?, last };
}

test "through a line change the card is on the output, and painted, blurred and hit in one place" {
    const wide = "WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW";
    for ([_]f64{ 110, 960, 1810 }) |x| {
        var scene: Scene = .init(testing.allocator, .en);
        defer scene.deinit();
        var state = tests.paused;
        state.playing = true;
        state.where.anchor.x = x;
        state.view = sung(wide);
        const first = (try step(&scene, state, 0)).?;
        var before = onOutput(first, first.layout.card);
        for ([_][]const u8{ "i", wide }, 1..) |words, change| {
            state.view = sung(words);
            for (0..49) |i| {
                const now = 1000 * @as(f64, @floatFromInt(change)) + @as(f64, @floatFromInt(i)) * 1000 / 240;
                const frame = try tests.tick(&scene, state, now);
                const card = onOutput(frame, frame.layout.input[0].?);
                try testing.expect(card.x >= 0 and right(card) <= area.width);
                try testing.expectEqual(card, onOutput(frame, frame.blur()[0].rect));
                const seen = try painted(&scene, frame);
                try testing.expectApproxEqAbs(@as(f64, @floatFromInt(card.x)), @as(f64, @floatFromInt(seen[0])), 1);
                try testing.expectApproxEqAbs(@as(f64, @floatFromInt(right(card))), @as(f64, @floatFromInt(seen[1])), 1);
                // It starts from where it was, and no side goes back.
                if (i == 0) try testing.expectEqual(before, card);
                const shrinks = change == 1;
                try testing.expect(if (shrinks) card.x >= before.x and right(card) <= right(before) else card.x <= before.x and right(card) >= right(before));
                before = card;
            }
            try testing.expect(!scene.last.?.animate);
        }
    }
}

test "the wheel resizes about the middle of the card that is seen, which only a side moves" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = tests.paused;
    // A short line's place, where this one is held back by the side.
    state.where.anchor.x = 110;
    state.view = sung("WWWWWWWWWWWWWWWWWWWW");
    var card = onOutput((try step(&scene, state, 0)).?, scene.last.?.layout.card);
    try testing.expectEqual(0, card.x);
    try testing.expect(card.width > 800);
    var middle = card.center().x;
    for ([_]f32{ 38, 32, 30, 34, 60, 58, 60 }, 1..) |size, i| {
        state.style.size = size;
        state.notice = .{ .size = size };
        const now: f64 = @floatFromInt(100 * i);
        const frame = (try step(&scene, state, now)).?;
        card = onOutput(frame, frame.layout.card);
        const half = @as(f64, @floatFromInt(card.width)) / 2;
        middle = std.math.clamp(middle, half, @as(f64, @floatFromInt(area.width)) - half);
        try testing.expectApproxEqAbs(middle, card.center().x, 1);
        // The bar goes with the card that a side has moved.
        try testing.expectApproxEqAbs(card.center().x, onOutput(frame, frame.layout.input[0].?).center().x, 1);
        try testing.expectApproxEqAbs(card.center().x, @as(f64, @floatFromInt(frame.layout.surface.x)) + frame.spots.bar.x + frame.spots.bar.width / 2, 1);
        // As the overlay does with the picture.
        state.where.anchor = frame.layout.place.?;
    }
    // The line itself, back at the end of the notice, stands there too.
    state.notice = null;
    card = onOutput((try step(&scene, state, 3000)).?, scene.last.?.layout.card);
    try testing.expectApproxEqAbs(middle, card.center().x, 1);
    // And so does a short one after it.
    state.view = sung("i");
    card = onOutput((try step(&scene, state, 4000)).?, scene.last.?.layout.card);
    try testing.expectApproxEqAbs(middle, card.center().x, 1);
}

test "many steps of the wheel far from the sides do not make the panel slide" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = tests.paused;
    state.where.anchor = .{ .x = 700.3, .y = 500.4 };
    const start = state.where.anchor;
    _ = try step(&scene, state, 0);
    for (0..40) |i| {
        state.style.size += if (i % 2 == 0) 2 else -2;
        state.notice = .{ .size = state.style.size };
        state.where.anchor = (try step(&scene, state, @floatFromInt(100 * (i + 1)))).?.layout.place.?;
    }
    try testing.expectApproxEqAbs(start.x, state.where.anchor.x, 0.001);
    try testing.expectApproxEqAbs(start.y, state.where.anchor.y, 0.001);
}

/// The brightest green of the picture, which is that of the text.
fn textLight(scene: *Scene, frame: scenes.Frame) !u8 {
    const canvas = try tests.canvasFor(frame);
    defer testing.allocator.free(canvas.pixels);
    scene.draw(canvas, frame);
    var result: u8 = 0;
    for (std.mem.bytesAsSlice(u32, canvas.pixels)) |pixel| result = @max(result, @as(u8, @truncate(pixel >> 8)));
    return result;
}

test "a line change interrupted by another goes on from what is on screen" {
    // Before the second line starts to show, while both do, and when it is alone.
    for ([_]f64{ 50, 90, 110, 150 }) |passed| {
        var scene: Scene = .init(testing.allocator, .en);
        defer scene.deinit();
        var state = tests.paused;
        state.playing = true;
        state.where.anchor.x = 400;
        state.view = sung("WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW");
        _ = try step(&scene, state, 0);
        state.view = sung("i");
        _ = try step(&scene, state, 1000);
        const before = try tests.tick(&scene, state, 1000 + passed);
        const light = try textLight(&scene, before);
        state.view = sung("WWWWWWWWWW");
        const after = try tests.tick(&scene, state, 1016 + passed);
        try testing.expectEqual(0, after.panel.change);
        // The line that shows more is the one that leaves.
        try testing.expect(scene.painter.previous.line.holds(if (passed < 100) "WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW" else "i"));
        try testing.expectEqual(onOutput(before, before.layout.card), onOutput(after, after.layout.card));
        try testing.expect(try textLight(&scene, after) <= light);
        // Interrupted once more, by a line that is as short again.
        const further = try tests.tick(&scene, state, 1050 + passed);
        const less = try textLight(&scene, further);
        state.view = sung("i");
        const last = try tests.tick(&scene, state, 1066 + passed);
        try testing.expectEqual(onOutput(further, further.layout.card), onOutput(last, last.layout.card));
        try testing.expect(try textLight(&scene, last) <= less);
        const rest = try tests.tick(&scene, state, 1266 + passed);
        try testing.expect(!rest.animate);
        try testing.expectEqual(400, onOutput(rest, rest.layout.card).center().x);
    }
}

test "the wheel during a line change resizes about the middle of the card on its way" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = tests.paused;
    state.playing = true;
    state.where.anchor.x = 384;
    state.style.width = 0.9;
    state.view = sung("WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW");
    _ = try step(&scene, state, 0);
    state.view = sung("i");
    _ = try step(&scene, state, 1000);
    const frame = try tests.tick(&scene, state, 1050);
    const middle = onOutput(frame, frame.layout.card).center().x;
    try testing.expect(middle > 500);
    state.style.size -= 2;
    state.notice = .{ .size = state.style.size };
    var moved = state;
    const resized = (try step(&scene, state, 1066)).?;
    try testing.expectApproxEqAbs(middle, onOutput(resized, resized.layout.card).center().x, 1);
    // Taken elsewhere since the last picture, it goes by the new place instead.
    moved.where.anchor = .{ .x = 1200, .y = 500 };
    moved.style.size -= 2;
    try testing.expectEqual(moved.where.anchor, (try step(&scene, moved, 1100)).?.layout.place.?);
}

test "at the least and the largest size the wheel moves nothing" {
    for ([_]f32{ 16, 96 }) |size| {
        var scene: Scene = .init(testing.allocator, .en);
        defer scene.deinit();
        var state = tests.paused;
        state.style.size = size;
        state.where.anchor.x = 150;
        state.view = sung("WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW");
        const before = (try step(&scene, state, 0)).?;
        state.notice = .{ .size = size };
        const told = (try step(&scene, state, 100)).?;
        try testing.expectEqual(null, told.layout.place);
        try testing.expectEqual(before.layout.card, told.layout.card);
        try testing.expectEqual(before.spots.bar, told.spots.bar);
    }
}

test "a drag takes the interrupted card along, and a side of the output stops it" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = tests.paused;
    state.playing = true;
    state.view = sung("WWWWWWWWWWWWWWWWWWWW");
    _ = try step(&scene, state, 0);
    state.view = sung("i");
    _ = try step(&scene, state, 1000);
    _ = try tests.tick(&scene, state, 1050);
    state.view = sung("WWWWWWWWWW");
    const start = try tests.tick(&scene, state, 1066);
    const card = onOutput(start, start.layout.card);
    state.where.anchor.x += 100;
    const along = try tests.tick(&scene, state, 1066);
    try testing.expectEqual(card.x + 100, onOutput(along, along.layout.card).x);
    state.where.anchor.x = 0;
    const held = try tests.tick(&scene, state, 1066);
    try testing.expectEqual(0, onOutput(held, held.layout.card).x);
}

test "a drag that begins and an output that changes end an interrupted change, with the card at its place" {
    for ([_]bool{ true, false }) |drags| {
        var scene: Scene = .init(testing.allocator, .en);
        defer scene.deinit();
        var state = tests.paused;
        state.playing = true;
        state.where.anchor.x = 150;
        state.style.width = 0.9;
        state.view = sung("WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW");
        _ = try step(&scene, state, 0);
        state.view = sung("i");
        _ = try step(&scene, state, 1000);
        _ = try tests.tick(&scene, state, 1016);
        state.view = sung("WW");
        const start = try tests.tick(&scene, state, 1032);
        try testing.expect(start.layout.card.width > 1000);
        if (drags) {
            const middle = start.layout.card.center();
            try testing.expectEqual(.drag, scene.button(middle, overlay.left_button, true).?);
            // A drag starts from the middle of the card that is seen.
            state.where.anchor = onOutput(start, start.layout.card).center();
        } else {
            // The new surface has not been anywhere yet, which `step` would fill in.
            state.where.area = .{ .width = 960, .height = 540 };
            state.where.anchor = .{ .x = 75, .y = 270 };
        }
        const frame = if (drags) try tests.tick(&scene, state, 1048) else (try scene.compose(state, 1048)).?;
        const card = onOutput(frame, frame.layout.card);
        try testing.expectEqual(1, frame.panel.change);
        try testing.expectEqual(overlay.stand(state.where, card.size()), card);
        try testing.expect(card.width < 300);
    }
}

test "a size only tried out leaves the panel's place alone, and chosen it takes the place it is seen at" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = tests.paused;
    state.where.anchor.x = 160;
    state.view = sung("WWWWW");
    const before = (try step(&scene, state, 0)).?;
    const chosen = state.style.size;
    state.style.size = 96;
    state.trying = true;
    const tried = (try step(&scene, state, 100)).?;
    const card = onOutput(tried, tried.layout.card);
    try testing.expect(card.center().x > 170);
    try testing.expectEqual(null, tried.layout.place);
    // Another line meanwhile is no reason either.
    state.view = sung("WWWWWW");
    try testing.expectEqual(null, (try step(&scene, state, 200)).?.layout.place);
    state.view = sung("WWWWW");
    _ = try step(&scene, state, 300);

    var dropped = state;
    dropped.style.size = chosen;
    dropped.trying = false;
    const back = (try step(&scene, dropped, 400)).?;
    try testing.expectEqual(before.layout, back.layout);

    _ = try step(&scene, state, 500);
    state.trying = false;
    const kept = (try step(&scene, state, 600)).?;
    try testing.expectEqual(card, onOutput(kept, kept.layout.card));
    try testing.expectApproxEqAbs(card.center().x, kept.layout.place.?.x, 1);
    // As the overlay does with the picture: that was all there was to do.
    state.where.anchor = kept.layout.place.?;
    try testing.expectEqual(null, try step(&scene, state, 700));
}
