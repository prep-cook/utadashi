//! The menu of the right button, by what it answers and shows, and the bar behind it.

const std = @import("std");
const types = @import("types");
const text = @import("text");
const menu = @import("menu");
const overlay = @import("overlay");
const paint = @import("paint");
const scenes = @import("scene.zig");
const tests = @import("tests.zig");
const Menu = scenes.Menu;

const testing = std.testing;
const items = std.enums.values(menu.Item);
const song: menu.State = .{ .language = .en, .playing = true, .song = true, .shifted = true, .several_screens = true };
const no_lyrics: menu.State = .{ .language = .en, .playing = true, .several_screens = true };

fn opened(state: menu.State) Menu {
    var result: Menu = .{};
    _ = result.begin(state, true);
    return result;
}

/// The middle of an item, from the corner of the menu.
fn middleOf(item: menu.Item) overlay.Point {
    var y: f64 = 4;
    for (items) |above| {
        if (above == item) break;
        y += if (above.label(song) == null) 9 else 28;
    }
    return .{ .x = 60, .y = y + if (item.label(song) == null) 4.5 else @as(f64, 14) };
}

fn point(on: *Menu, at: overlay.Point) !void {
    try testing.expectEqual(null, on.take(.{ .pointer = at }));
}

fn button(on: *Menu, code: u32, pressed: bool) ?Menu.Answer {
    return on.take(.{ .button = .{ .code = code, .pressed = pressed } });
}

fn lit(on: *const Menu) ?menu.Item {
    var probe = on.*;
    probe.presented(120);
    return items[probe.shown.?.hot orelse return null];
}

test "the menu is as wide as its longest text in every language, and has the rows of the design" {
    // The approved pictures have 199 in English and 154 in Chinese.
    for (std.enums.values(text.Language)) |language| {
        var on: Menu = .{};
        const outline = on.begin(.{ .language = language, .playing = true, .song = true }, true);
        try testing.expectEqual(343, outline.card.height);
        const wide: f64 = @floatFromInt(outline.card.width);
        try testing.expect(wide > 130 and wide < 240);
        // Eleven rows of 28 and three rules of 9, 4 from the edges.
        try point(&on, .{ .x = 4, .y = 4 });
        try testing.expectEqual(.visibility, lit(&on).?);
        try point(&on, .{ .x = wide - 4.5, .y = 338.5 });
        try testing.expectEqual(.quit, lit(&on).?);
        for ([_]overlay.Point{ .{ .x = 3.5, .y = 10 }, .{ .x = 10, .y = 3.5 }, .{ .x = wide - 4, .y = 10 }, .{ .x = 10, .y = 339 }, .{ .x = 10, .y = 64.5 }, .{ .x = -20, .y = 10 } }) |off| {
            try point(&on, off);
            try testing.expectEqual(null, lit(&on));
        }
        // There is room for the shadow, and it is whole pixels at a scale in quarters.
        try testing.expect(outline.card.x > 0 and outline.card.y > 0 and outline.size.width > outline.card.width + 40);
        try testing.expectEqual(0, outline.size.width % 4 + outline.size.height % 4);
    }
}

test "each item of the table is in the menu at its place, and a click asks for what it says" {
    for (items) |item| {
        var on = opened(song);
        try point(&on, middleOf(item));
        try testing.expectEqual(null, button(&on, overlay.left_button, true));
        const answer = button(&on, overlay.left_button, false);
        const wanted = item.choice(song);
        try testing.expectEqualDeep(if (wanted) |choice| @as(?Menu.Answer, .{ .choose = choice }) else null, answer);
        try testing.expectEqual(wanted != null, lit(&on) != null);
    }
}

test "what cannot be chosen takes no highlight, no click and no key" {
    var on = opened(no_lyrics);
    try point(&on, middleOf(.wrong));
    try testing.expectEqual(null, lit(&on));
    _ = button(&on, overlay.left_button, true);
    try testing.expectEqual(null, button(&on, overlay.left_button, false));
    try testing.expectEqual(null, on.take(.{ .key = .enter }));
    // The song's lyrics come while the menu is open.
    try testing.expect(on.follow(song, 1, true));
    try testing.expectEqual(.wrong, lit(&on).?);
    try testing.expectEqualDeep(Menu.Answer{ .choose = .wrong }, on.take(.{ .key = .enter }).?);
}

test "a press acts where it is let go, and only on an entry" {
    var on = opened(song);
    try point(&on, middleOf(.quit));
    _ = button(&on, overlay.left_button, true);
    try point(&on, middleOf(.lock));
    try testing.expectEqualDeep(Menu.Answer{ .choose = .lock }, button(&on, overlay.left_button, false).?);

    on = opened(song);
    try point(&on, middleOf(.quit));
    _ = button(&on, overlay.left_button, true);
    try testing.expectEqual(null, on.take(.left));
    try testing.expectEqual(null, button(&on, overlay.left_button, false));
    try testing.expect(on.open);
}

test "the button that opened the menu chooses when it was moved to an entry, and not in a click" {
    // A menu moved to be whole on the output came up with an entry under the pointer.
    var on = opened(song);
    try testing.expectEqual(null, on.take(.{ .placed = middleOf(.quit) }));
    try point(&on, .{ .x = middleOf(.quit).x + 2, .y = middleOf(.quit).y });
    try testing.expectEqual(null, button(&on, overlay.right_button, false));
    // Moving with no button down gives the next release nothing.
    try point(&on, middleOf(.lock));
    try testing.expectEqual(null, button(&on, overlay.left_button, false));

    // One motion is enough: the way is from where the press was.
    on = opened(song);
    try testing.expectEqual(null, on.take(.{ .placed = .{ .x = 0, .y = 0 } }));
    try point(&on, middleOf(.earlier));
    try testing.expectEqualDeep(Menu.Answer{ .choose = .earlier }, button(&on, overlay.right_button, false).?);
}

test "a second right click, Escape and the compositor close the menu" {
    var on = opened(song);
    try point(&on, middleOf(.quit));
    try testing.expectEqualDeep(Menu.Answer.close, button(&on, overlay.right_button, true).?);
    try testing.expectEqualDeep(Menu.Answer.close, on.take(.{ .key = .escape }).?);
    try testing.expectEqual(null, on.take(.closed));
    try testing.expect(!on.open);
    // What was on its way for the menu that is gone.
    try testing.expectEqual(null, on.take(.{ .key = .enter }));
}

test "the keys go over what can be chosen, and around the ends" {
    var on = opened(no_lyrics);
    const presses = [_]struct { overlay.Key, menu.Item }{
        .{ .down, .visibility },     .{ .down, .lock },      .{ .down, .search },     .{ .down, .next_output },
        .{ .down, .reset_position }, .{ .up, .next_output }, .{ .up, .search },       .{ .end, .quit },
        .{ .down, .visibility },     .{ .up, .quit },        .{ .home, .visibility },
    };
    for (presses) |press| {
        try testing.expectEqual(null, on.take(.{ .key = press[0] }));
        try testing.expectEqual(press[1], lit(&on).?);
    }
    on = opened(no_lyrics);
    _ = on.take(.{ .key = .up });
    try testing.expectEqualDeep(Menu.Answer{ .choose = .quit }, on.take(.{ .key = .enter }).?);
}

test "a click is for the row under the mouse, Enter for the one the keys have come to" {
    var on = opened(song);
    try point(&on, middleOf(.settings));
    _ = on.take(.{ .key = .end });
    try testing.expectEqual(.quit, lit(&on).?);
    _ = button(&on, overlay.left_button, true);
    try testing.expectEqualDeep(Menu.Answer{ .choose = .settings }, button(&on, overlay.left_button, false).?);
    try testing.expectEqualDeep(Menu.Answer{ .choose = .quit }, on.take(.{ .key = .enter }).?);
    // The mouse takes the highlight back.
    try point(&on, middleOf(.settings));
    try testing.expectEqual(.settings, lit(&on).?);
}

test "other lyrics or another song take back a press on an entry about the song, and on no other" {
    for (items) |item| {
        const wanted = item.choice(song) orelse continue;
        var on = opened(song);
        try testing.expect(on.follow(song, 1, true));
        try point(&on, middleOf(item));
        _ = button(&on, overlay.left_button, true);
        try testing.expect(on.follow(song, 2, true));
        const answer = button(&on, overlay.left_button, false);
        switch (item) {
            .search, .wrong, .earlier, .later, .reset_timing => try testing.expectEqual(null, answer),
            else => try testing.expectEqualDeep(Menu.Answer{ .choose = wanted }, answer.?),
        }
        // A press made after it counts.
        _ = button(&on, overlay.left_button, true);
        try testing.expectEqualDeep(Menu.Answer{ .choose = wanted }, button(&on, overlay.left_button, false).?);
    }
}

test "the menu is drawn again for another highlight, entry, theme or scale, and for nothing else" {
    var on = opened(no_lyrics);
    try testing.expect(on.stale(120));
    on.presented(120);
    try testing.expect(!on.stale(120));
    // Over nothing, over what cannot be chosen, and within one entry.
    try point(&on, middleOf(.song_rule));
    try point(&on, middleOf(.wrong));
    try testing.expect(on.follow(no_lyrics, 0, true));
    try testing.expect(!on.stale(120));
    try point(&on, middleOf(.lock));
    try testing.expect(on.stale(120));
    on.presented(120);
    try point(&on, .{ .x = 70, .y = middleOf(.lock).y + 5 });
    try testing.expect(!on.stale(120));
    try testing.expect(on.stale(150));
    try testing.expect(on.follow(song, 0, true));
    try testing.expect(on.stale(120));
    on.presented(120);
    try testing.expect(on.follow(song, 0, false));
    try testing.expect(on.stale(120));
}

test "a menu that would take another size is not to stay" {
    var on = opened(song);
    try testing.expect(!on.follow(.{ .language = .zh_cn, .playing = true, .song = true }, 0, true));
}

test "the bar stays as it is while the menu is open, and answers the pointer afterwards" {
    var scene = try tests.hovering(tests.paused);
    defer scene.deinit();
    const at = tests.buttonCenter(&scene, .earlier);
    scene.pointerAt(at);
    _ = try tests.tick(&scene, tests.paused, 5000);
    try testing.expectEqual(scenes.Action.menu, scene.button(at, overlay.right_button, true).?);
    try testing.expectEqual(null, scene.button(at, overlay.right_button, false));
    var under = tests.paused;
    under.menu = true;
    // The label goes, and the button stays lit.
    const opening = try tests.tick(&scene, under, 5900);
    try testing.expectEqual(null, opening.label);
    try testing.expectEqual(types.Button.earlier, opening.panel.pointed.?.button);
    // On the menu it is not on the panel; elsewhere on the panel it is let alone too.
    for ([_]?overlay.Point{ null, tests.buttonCenter(&scene, .quit) }) |on| {
        if (on) |there| scene.pointerAt(there) else scene.pointerLeft();
        try testing.expectEqual(null, try tests.step(&scene, under, 6000));
        try testing.expectEqual(1, scene.last.?.panel.bar.?);
    }
    // Closed with the pointer on the panel, the bar is there with that button lit.
    const back = try tests.tick(&scene, tests.paused, 7000);
    try testing.expectEqual(types.Button.quit, back.panel.pointed.?.button);
    // And closed with it elsewhere, the bar goes.
    try testing.expectEqual(null, (try tests.tick(&scene, under, 7100)).label);
    scene.pointerLeft();
    try testing.expectEqual(null, try tests.step(&scene, under, 7200));
    _ = try tests.tick(&scene, tests.paused, 8000);
    const gone = try tests.tick(&scene, tests.paused, 8200);
    try testing.expectEqual(0, gone.panel.bar.?);
}

test "a bar fading in stops under the menu and goes on from there" {
    var scene: scenes.Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const first = (try tests.step(&scene, tests.paused, 0)).?;
    scene.pointerAt(first.layout.card.center());
    _ = try tests.step(&scene, tests.paused, 1000);
    const half = try tests.tick(&scene, tests.paused, 1050);
    try testing.expect(half.panel.bar.? > 0 and half.panel.bar.? < 1);
    var under = tests.paused;
    under.menu = true;
    // One picture to come to rest in, and no more.
    if (try tests.step(&scene, under, 1060)) |rest| try testing.expectEqual(half.panel.bar.?, rest.panel.bar.?);
    try testing.expectEqual(half.panel.bar.?, scene.last.?.panel.bar.?);
    try testing.expectEqual(null, try tests.step(&scene, under, 3000));
    // No picture of the time under the menu, however long it was.
    if (try tests.step(&scene, tests.paused, 5000)) |after| try testing.expectApproxEqAbs(half.panel.bar.?, after.panel.bar.?, 0.001);
    const done = try tests.tick(&scene, tests.paused, 5100);
    try testing.expectEqual(1, done.panel.bar.?);
}

test "a line goes on under the open menu" {
    var scene = try tests.hovering(tests.paused);
    defer scene.deinit();
    var next = tests.paused;
    next.menu = true;
    next.view.lyric.text = "another line";
    next.view.lyric.line = 1;
    const frame = try tests.tick(&scene, next, 5000);
    try testing.expectEqualStrings("another line", frame.panel.content.lyric.text);
    try testing.expect(frame.panel.hovered);
}

test "the menu takes the place of a left button held meanwhile, and a locked panel has none" {
    var scene = try tests.hovering(tests.paused);
    defer scene.deinit();
    const at = tests.buttonCenter(&scene, .quit);
    try testing.expectEqual(null, scene.button(at, overlay.left_button, true));
    try testing.expectEqual(scenes.Action.menu, scene.button(at, overlay.right_button, true).?);
    try testing.expectEqual(null, scene.button(at, overlay.left_button, false));
    var locked = tests.paused;
    locked.locked = true;
    _ = try tests.tick(&scene, locked, 6000);
    try testing.expectEqual(null, scene.button(tests.buttonCenter(&scene, .lock), overlay.right_button, true));
}

fn pixelAt(canvas: types.Canvas, x: f64, y: f64) u32 {
    const column: usize = @trunc(x * canvas.scale);
    const row: usize = @trunc(y * canvas.scale);
    return std.mem.bytesAsSlice(u32, canvas.pixels[row * canvas.stride ..])[column];
}

test "the picture has the menu's colours, its highlight, and disabled text that is fainter" {
    for ([_]f64{ 1, 1.25, 1.5, 2 }) |scale| for ([_]bool{ true, false }) |dark| {
        var on: Menu = .{};
        const outline = on.begin(no_lyrics, dark);
        try point(&on, middleOf(.lock));
        const width: u32 = @round(@as(f64, @floatFromInt(outline.size.width)) * scale);
        const height: u32 = @round(@as(f64, @floatFromInt(outline.size.height)) * scale);
        const pixels = try testing.allocator.alignedAlloc(u8, .of(u32), width * height * 4);
        defer testing.allocator.free(pixels);
        // What a buffer used before holds.
        @memset(pixels, 0x7f);
        const canvas: types.Canvas = .{ .pixels = pixels, .width = width, .height = height, .stride = width * 4, .scale = scale };
        on.draw(canvas);
        const x: f64 = @floatFromInt(outline.card.x);
        const y: f64 = @floatFromInt(outline.card.y);
        const wide: f64 = @floatFromInt(outline.card.width);
        const card: u32 = if (dark) 0xff2c2c30 else 0xffffffff;
        try testing.expectEqual(card, pixelAt(canvas, x + wide - 20, y + 18));
        const hot = pixelAt(canvas, x + wide - 20, y + 46);
        try testing.expect(hot != card and hot >> 24 == 0xff);
        try testing.expectEqual(0, pixelAt(canvas, 0, 0));
        // Its shadow, and more of it below than above.
        const below = pixelAt(canvas, x + wide / 2, y + 315 + 4) >> 24;
        try testing.expect(below > pixelAt(canvas, x + wide / 2, y - 4) >> 24 and below > 0x10);
        // The farthest a pixel of the text goes from the card, for one entry and another.
        var reached: [2]u32 = @splat(0);
        for (&reached, [_]menu.Item{ .search, .wrong }) |*most, item| {
            for (0..40) |across| for (0..24) |down| {
                const pixel = pixelAt(canvas, x + 16 + @as(f64, @floatFromInt(across)), y + middleOf(item).y - 12 + @as(f64, @floatFromInt(down)));
                const green = pixel >> 8 & 0xff;
                most.* = @max(most.*, if (dark) green - 0x2c else 0xff - green);
            };
        }
        try testing.expect(reached[0] > 150 and reached[1] > 40 and reached[1] < 110);
    };
}
