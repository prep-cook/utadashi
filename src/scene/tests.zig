//! The behaviour of the scene, as `main` drives it.

const std = @import("std");
const types = @import("types");
const text = @import("text");
const session = @import("session");
const paint = @import("paint");
const overlay = @import("overlay");
const scenes = @import("scene.zig");

const Scene = scenes.Scene;
const State = scenes.State;
const Frame = scenes.Frame;
const Action = scenes.Action;
const Ms = types.Ms;
const testing = std.testing;
const screen: types.Size = .{ .width = 1920, .height = 1080 };
const middle: overlay.Place = .{ .anchor = .{ .x = 960, .y = 900 }, .area = screen };

fn singing(words: []const u8, translation: ?[]const u8, fraction: f32) session.View {
    return .{ .lyric = .{ .line = 0, .text = words, .sung = .{ .to = words.len, .fraction = fraction }, .translation = translation } };
}

const default_size = (types.Style{}).size;
pub const paused: State = .{ .view = singing("a line that is long enough for the bar", "its translation", 0.5), .where = middle };

/// A picture that is another than the one before.
pub fn tick(scene: *Scene, state: State, now: f64) !Frame {
    return (try step(scene, state, now)).?;
}

/// Composes and presents, as `main` does when there is room for a picture. Null when
/// nothing was to be drawn. Does the overlay's part: the surface is where the last frame
/// put it unless the state says otherwise, and a pointer on it stays where it is on the
/// screen.
pub fn step(scene: *Scene, state: State, now: f64) !?Frame {
    var known = state;
    if (known.surface == null) known.surface = if (scene.last) |last| last.layout.surface else null;
    const frame = try scene.compose(known, now) orelse return null;
    if (known.surface) |from| {
        if (scene.pointer) |*at| {
            at.x += @floatFromInt(from.x - frame.layout.surface.x);
            at.y += @floatFromInt(from.y - frame.layout.surface.y);
        }
    }
    scene.presented(frame);
    return frame;
}

pub fn buttonCenter(scene: *const Scene, which: types.Button) overlay.Point {
    var open = scene.last.?.panel;
    open.hovered = true;
    const rect = paint.buttons(open, scene.last.?.spots).get(which).?;
    return .{ .x = rect.x + rect.width / 2, .y = rect.y + rect.height / 2 };
}

/// A scene with the pointer on the card and the bar fully open.
pub fn hovering(state: State) !Scene {
    var scene: Scene = .init(testing.allocator, .en);
    errdefer scene.deinit();
    const first = (try step(&scene, state, 0)).?;
    scene.pointerAt(first.layout.card.center());
    _ = try step(&scene, state, 1000);
    _ = try tick(&scene, state, 2000);
    return scene;
}

/// What `frame` is drawn on, a pixel for each logical one. The caller frees its pixels.
pub fn canvasFor(frame: Frame) !types.Canvas {
    const size = frame.layout.surface;
    const stride = size.width * @sizeOf(u32);
    const pixels = try testing.allocator.alignedAlloc(u8, .of(u32), stride * size.height);
    return .{ .pixels = pixels, .width = size.width, .height = size.height, .stride = stride, .scale = 1 };
}

pub fn click(scene: *Scene, at: overlay.Point) ?Action {
    if (scene.button(at, overlay.left_button, true)) |action| return action;
    return scene.button(at, overlay.left_button, false);
}

test "at rest only the card takes the pointer, and a still paused panel is left alone" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const frame = (try step(&scene, paused, 0)).?;
    try testing.expectEqual(overlay.Input{ frame.layout.card, null }, frame.layout.input);
    try testing.expectEqual(1, frame.blur().len);
    try testing.expect(!frame.animate);
    try testing.expectEqual(null, try step(&scene, paused, 5000));
    // Below the card and off to its side are its margins.
    scene.pointerAt(.{ .x = 5, .y = 5 });
    try testing.expectEqual(null, try step(&scene, paused, 6000));
}

test "the pointer on the card opens the bar over 100 ms and the region reaches up to it" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const rest = (try step(&scene, paused, 0)).?;
    scene.pointerAt(rest.layout.card.center());
    const start = (try step(&scene, paused, 1000)).?;
    try testing.expect(start.panel.hovered and start.animate);
    try testing.expectEqual(0, start.panel.bar.?);
    const zone = start.layout.input[1].?;
    try testing.expectEqual(start.layout.card.y, zone.y + @as(i32, @intCast(zone.height)));
    try testing.expectEqual(38 + 8, zone.height);
    const half = try tick(&scene, paused, 1050);
    try testing.expectEqual(0.5, half.panel.bar.?);
    try testing.expectEqual(2, half.blur().len);
    const open = try tick(&scene, paused, 1100);
    try testing.expect(!open.animate);
    try testing.expectEqual(null, try step(&scene, paused, 1200));

    // In the gap on the way to a button the bar stays.
    scene.pointerAt(.{ .x = zone.center().x, .y = @floatFromInt(rest.layout.card.y - 3) });
    try testing.expectEqual(null, try step(&scene, paused, 1300));
    // Gone, the fade goes back, and the bar's place lets clicks through once it has.
    scene.pointerLeft();
    const leaving = (try step(&scene, paused, 2000)).?;
    try testing.expect(leaving.animate and leaving.layout.input[1] != null);
    const gone = try tick(&scene, paused, 2100);
    try testing.expectEqual(null, gone.layout.input[1]);
    try testing.expectEqual(1, gone.blur().len);
    try testing.expect(!gone.animate);
}

test "a fade turned around half way goes on from where it was" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const rest = (try step(&scene, paused, 0)).?;
    scene.pointerAt(rest.layout.card.center());
    _ = try step(&scene, paused, 1000);
    _ = try tick(&scene, paused, 1075);
    scene.pointerLeft();
    try testing.expectEqual(0.75, (try step(&scene, paused, 1075)).?.panel.bar.?);
    try testing.expectEqual(0.25, (try tick(&scene, paused, 1125)).panel.bar.?);
}

test "each picture is another while the line is sung, and not while paused" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var playing = paused;
    playing.playing = true;
    try testing.expect((try step(&scene, playing, 0)).?.animate);
    // Also when the player has not told of any progress: the next picture may be the one that does.
    try testing.expect((try step(&scene, playing, 10)).?.animate);
    // Paused with nothing else changed, it comes to rest in one more.
    try testing.expect(!(try step(&scene, paused, 15)).?.animate);
    try testing.expectEqual(null, try step(&scene, paused, 16));
    playing.view = singing("a line that is long enough for the bar", "its translation", 1);
    try testing.expect(!(try step(&scene, playing, 20)).?.animate);
    // Played from the very start of a line, where the fraction says the same as the zeroed one.
    var still = paused;
    still.view = singing("another line", "", 0);
    _ = try step(&scene, still, 1000);
    still.playing = true;
    try testing.expect((try step(&scene, still, 2000)).?.animate);
}

/// Playing, at the end of a line, where nothing moves by itself.
const played: State = .{ .view = singing("a line that is long enough for the bar", "its translation", 1), .playing = true, .where = middle };

test "a new line crosses over for 200 ms" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    try testing.expectEqual(1, (try step(&scene, played, 0)).?.panel.change);
    var next = played;
    next.view = singing("the line after it", "", 1);
    const start = (try step(&scene, next, 1000)).?;
    try testing.expect(start.animate);
    try testing.expectEqual(0, start.panel.change);
    try testing.expectEqual(0.5, (try tick(&scene, next, 1100)).panel.change);
    try testing.expect(!(try tick(&scene, next, 1200)).animate);
    // The same words sung again are another line.
    next.view.lyric.line = 1;
    try testing.expectEqual(0, (try step(&scene, next, 2000)).?.panel.change);
    // Off the screen and back, nothing crosses over.
    scene.reset();
    try testing.expectEqual(1, (try step(&scene, played, 3000)).?.panel.change);
}

test "while paused, and for a shift, a change is one still frame" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, paused, 0);
    // A seek while paused, then what takes a line's place.
    var sought = paused;
    sought.view = singing("the line after it", "", 0);
    var song = paused;
    song.view = .{ .song = .{ .title = "t", .artist = "a" } };
    var searching = paused;
    searching.view = .{ .searching = .{ .title = "t", .artist = "a" } };
    var noticed = played;
    noticed.notice = .{ .adjustment = 100 };
    for ([_]State{ sought, song, searching, noticed }, 1..) |state, i| {
        const now: f64 = @floatFromInt(1000 * i);
        const frame = (try step(&scene, state, now)).?;
        try testing.expect(!frame.animate);
        try testing.expectEqual(1, frame.panel.change);
        try testing.expectEqual(null, try step(&scene, state, now + 50));
    }
}

test "a pause in the middle of a change ends it" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, played, 0);
    var next = played;
    next.view = singing("the line after it", "", 1);
    try testing.expect((try step(&scene, next, 1000)).?.animate);
    next.playing = false;
    const frame = (try step(&scene, next, 1100)).?;
    try testing.expect(!frame.animate);
    try testing.expectEqual(1, frame.panel.change);
}

test "a button acts on release over itself, and anywhere else drags" {
    var scene = try hovering(paused);
    defer scene.deinit();
    const earlier = buttonCenter(&scene, .earlier);
    scene.pointerAt(earlier);
    try testing.expectEqual(types.Pointed{ .button = .earlier }, (try step(&scene, paused, 3000)).?.panel.pointed.?);
    try testing.expectEqual(overlay.Cursor.button, scene.cursor());
    try testing.expectEqual(null, scene.button(earlier, overlay.left_button, true));
    try testing.expect((try step(&scene, paused, 3001)).?.panel.pointed.?.pressed);
    try testing.expectEqual(Action{ .button = .earlier }, scene.button(earlier, overlay.left_button, false).?);

    // Released elsewhere, nothing happens.
    _ = scene.button(earlier, overlay.left_button, true);
    const later = buttonCenter(&scene, .later);
    scene.pointerAt(later);
    try testing.expectEqual(null, (try step(&scene, paused, 3002)).?.panel.pointed);
    try testing.expectEqual(null, scene.button(later, overlay.left_button, false));

    const card = scene.last.?.layout.card.center();
    scene.pointerAt(card);
    try testing.expectEqual(overlay.Cursor.default, scene.cursor());
    try testing.expectEqual(Action.drag, scene.button(card, overlay.left_button, true).?);
    try testing.expectEqual(null, scene.button(card, overlay.left_button, false));
    // The middle button is nothing.
    try testing.expectEqual(null, scene.button(card, overlay.left_button + 2, true));
}

test "a locked panel takes the pointer on its lock only, and shows it there" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var locked = paused;
    locked.locked = true;
    // Past the while in which a lock just seen shows by itself.
    _ = try step(&scene, locked, -10000);
    const rest = try tick(&scene, locked, -5000);
    const lock = rest.layout.input[0].?;
    try testing.expectEqual(null, rest.layout.input[1]);
    try testing.expectEqual(30, lock.width);
    try testing.expectEqual(rest.layout.card.center().x, lock.center().x);
    try testing.expectEqual(1, rest.blur().len);

    scene.pointerAt(rest.layout.card.center());
    try testing.expectEqual(null, try step(&scene, locked, 10));
    try testing.expectEqual(null, scene.button(rest.layout.card.center(), overlay.left_button, true));

    scene.pointerAt(lock.center());
    try testing.expect((try step(&scene, locked, 1000)).?.panel.hovered);
    try testing.expectEqual(2, (try tick(&scene, locked, 1100)).blur().len);
    try testing.expectEqual(Action{ .button = .lock }, click(&scene, lock.center()).?);
}

test "locking by the button in the bar does not count as hovering with the pointer elsewhere" {
    var scene = try hovering(paused);
    defer scene.deinit();
    scene.pointerAt(buttonCenter(&scene, .lock));
    _ = try step(&scene, paused, 3000);
    var locked = paused;
    locked.locked = true;
    try testing.expect(!(try step(&scene, locked, 4000)).?.panel.hovered);
}

test "a second press lands after the panel narrowed under a still pointer" {
    var scene = try hovering(paused);
    defer scene.deinit();
    var at = buttonCenter(&scene, .earlier);
    scene.pointerAt(at);
    try testing.expectEqual(Action{ .button = .earlier }, click(&scene, at).?);
    _ = try step(&scene, paused, 3000);
    const before = scene.last.?;

    var noticed = paused;
    noticed.notice = .{ .adjustment = 100 };
    const narrow = (try step(&scene, noticed, 4000)).?;
    try testing.expect(narrow.layout.surface.width < before.layout.surface.width);
    // The card keeps its height, so the bar keeps its place, and the pointer is still on the button.
    try testing.expectEqual(before.layout.surface.height, narrow.layout.surface.height);
    try testing.expect(narrow.panel.hovered);
    at.x -= @floatFromInt(narrow.layout.surface.x - before.layout.surface.x);
    try testing.expectEqual(at, scene.pointer.?);
    try testing.expectEqual(overlay.Cursor.button, scene.cursor());
    try testing.expectEqual(Action{ .button = .earlier }, click(&scene, scene.pointer.?).?);
}

test "a press on a button of the song is dropped with the song, one to lock or quit is not" {
    var scene = try hovering(paused);
    defer scene.deinit();
    for ([_]types.Button{ .search, .earlier, .later, .lock, .quit }) |which| {
        const at = buttonCenter(&scene, which);
        scene.pointerAt(at);
        try testing.expectEqual(null, scene.button(at, overlay.left_button, true));
        scene.dropSongPress();
        const action = scene.button(at, overlay.left_button, false);
        if (which == .lock or which == .quit) {
            try testing.expectEqual(Action{ .button = which }, action.?);
        } else try testing.expectEqual(null, action);
    }
}

/// The left edge of a button on the output.
fn onOutput(scene: *const Scene, which: types.Button) f64 {
    return @as(f64, @floatFromInt(scene.last.?.layout.surface.x)) + buttonCenter(scene, which).x - paint.button_size / 2.0;
}

test "near a side of the output the bar stays on it, and stands still under the pointer as the card changes width" {
    const wide = "a line much longer than the other ones, so that the card is far wider than the bar";
    for ([_]f64{ 0, 59, 150, 400, 960, 1520, 1770, 1861, 1920 }) |x| {
        var state = paused;
        state.where.anchor.x = x;
        var scene = try hovering(state);
        defer scene.deinit();
        const earlier = onOutput(&scene, .earlier);
        const search = onOutput(&scene, .search);
        try testing.expect(search >= 0);
        try testing.expect(onOutput(&scene, .quit) + paint.button_size <= screen.width);
        scene.pointerAt(buttonCenter(&scene, .earlier));
        for ([_][]const u8{ "i", wide, "i" }, 1..) |words, i| {
            state.view = singing(words, "its translation", 0);
            const frame = (try step(&scene, state, @floatFromInt(3000 + 100 * i))).?;
            try testing.expectEqual(earlier, onOutput(&scene, .earlier));
            try testing.expectEqual(search, onOutput(&scene, .search));
            // Painted, hit and given the pointer in one place.
            const glass = frame.blur()[1].rect;
            const zone = frame.layout.input[1].?;
            try testing.expectEqual(glass.x, zone.x);
            try testing.expectEqual(glass.width, zone.width);
            try testing.expectEqual(overlay.Cursor.button, scene.cursor());
            try testing.expect(glass.x >= 0 and glass.x + @as(i32, @intCast(glass.width)) <= frame.layout.surface.width);
        }
        try testing.expectEqual(Action{ .button = .earlier }, click(&scene, scene.pointer.?).?);
    }
}

test "the bar is centred over the card, and the lone lock stays on the output too" {
    var scene = try hovering(paused);
    defer scene.deinit();
    const frame = scene.last.?;
    // The bar is an odd number of pixels wide.
    try testing.expectApproxEqAbs(frame.layout.card.center().x, frame.blur()[1].rect.center().x, 0.5);
    for ([_]f64{ 0, 1920 }) |x| {
        var locked = paused;
        locked.locked = true;
        locked.where.anchor.x = x;
        var other: Scene = .init(testing.allocator, .en);
        defer other.deinit();
        const rest = (try step(&other, locked, 0)).?;
        const lock = rest.layout.input[0].?;
        const left = rest.layout.surface.x + lock.x;
        try testing.expect(left >= 0 and left + @as(i32, @intCast(lock.width)) <= screen.width);
    }
}

test "a notice keeps the rows of what it takes the place of" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    for ([_]session.View{ singing("words", "translation", 0), singing("words", null, 0), .{ .song = .{ .title = "t", .artist = "a" } } }, 0..) |view, i| {
        var state = paused;
        state.view = view;
        const now: f64 = @floatFromInt(1000 * i);
        const plain = (try tick(&scene, state, now)).layout.surface.height;
        state.notice = .{ .adjustment = -200 };
        const noticed = try tick(&scene, state, now + 500);
        try testing.expectEqual(plain, noticed.layout.surface.height);
        if (noticed.panel.content == .lyric) {
            const lyric = noticed.panel.content.lyric;
            try testing.expectEqualDeep(types.Sung{ .to = lyric.text.len, .fraction = 1 }, lyric.sung);
        }
    }
}

test "with the card at the top of the output the bar goes under it" {
    var state = paused;
    state.where.anchor.y = 0;
    var scene = try hovering(state);
    defer scene.deinit();
    const frame = scene.last.?;
    try testing.expect(frame.spots.bar.y > frame.spots.card.y);
    const zone = frame.layout.input[1].?;
    try testing.expectEqual(frame.layout.card.y + @as(i32, @intCast(frame.layout.card.height)), zone.y);
    // The card touches the edge; its margin is above the output.
    try testing.expectEqual(0, frame.layout.surface.y + frame.layout.card.y);
    try testing.expect(frame.layout.surface.y < 0);
}

test "after a drag the pointer is where the overlay has the surface, not where it was drawn" {
    var scene = try hovering(paused);
    defer scene.deinit();
    const at = scene.pointer.?;
    // The overlay has taken the surface elsewhere without a frame being drawn.
    var dragged = paused;
    dragged.where.anchor = .{ .x = 300, .y = 300 };
    dragged.surface = scene.last.?.layout.surface;
    dragged.surface.?.x -= 660;
    dragged.surface.?.y -= 600;
    scene.pointerAt(at);
    // None is the same picture as before, the bar open in it.
    const frame = try scene.compose(dragged, 3000) orelse scene.last.?;
    try testing.expect(frame.panel.hovered);
}

fn named(title: []const u8, artist: []const u8, countdown: ?u32) session.View {
    return .{ .song = .{ .title = title, .artist = artist, .countdown = countdown } };
}

test "a counted wait keeps the card from one number to the next, and draws each" {
    var scene: Scene = .init(testing.allocator, .zh_tw);
    defer scene.deinit();
    // Large type, so that the card is wider than the least there is.
    var state: State = .{ .view = named("a", "陈粒", 100), .style = .{ .size = 96 }, .playing = true, .where = middle };
    const first = (try step(&scene, state, 0)).?;
    try testing.expectEqualStrings("陈粒", first.panel.content.song.below.?.text);
    try testing.expectEqualStrings(" · 100 秒", first.panel.content.song.below.?.tail);
    for ([_]u32{ 10, 9 }) |seconds| {
        state.view.song.countdown = seconds;
        const next = (try step(&scene, state, 1000)).?;
        // Another number is no other card: nothing crosses over.
        try testing.expectEqual(1, next.panel.change);
        try testing.expectEqualDeep(first.layout, next.layout);
    }
    try testing.expectEqual(null, try step(&scene, state, 1001));
    // A shift says so in the name's place, in the same card.
    state.notice = .{ .adjustment = 100 };
    const shifted = (try step(&scene, state, 1002)).?;
    try testing.expectEqual(first.layout.card.height, shifted.layout.card.height);
}

test "a line, the name between lines and the state of a lookup stand in a card of one height" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = paused;
    const height = (try step(&scene, state, 0)).?.layout.card.height;
    const views = [_]session.View{
        named("t", "a", 7),
        named("t", "a", null),
        named("t", "", null),
        .{ .searching = .{ .title = "t", .artist = "a" } },
        .{ .no_lyrics = .{ .title = "t", .artist = "a" } },
        .{ .offline = .{ .title = "t", .artist = "" } },
    };
    for (views) |view| {
        state.view = view;
        try testing.expectEqual(height, (try tick(&scene, state, 1000)).layout.card.height);
    }
    // Without translations: one row, for the lines and for the name.
    state.view = singing("words", null, 0);
    const single = (try tick(&scene, state, 2000)).layout.card.height;
    try testing.expect(single < height);
    state.view = .{ .song = .{ .title = "t", .artist = "a", .countdown = 7, .single = true } };
    const wait = try tick(&scene, state, 3000);
    try testing.expectEqual(single, wait.layout.card.height);
    try testing.expectEqualStrings(" · 7 s", wait.panel.content.song.title.tail);
}

test "a card moving by less than a pixel is painted so" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, played, 0);
    var state = played;
    state.view = singing("short", "", 1);
    _ = try step(&scene, state, 1000);
    var pictures: [2]u64 = undefined;
    // Late in the change, a fifth of a millisecond moves a side by a tenth of a pixel.
    for ([_]f64{ 1150, 1150.2 }, &pictures) |now, *picture| {
        const frame = try tick(&scene, state, now);
        const canvas = try canvasFor(frame);
        defer testing.allocator.free(canvas.pixels);
        scene.draw(canvas, frame);
        // A row below the text, across the card's sides.
        const row: usize = @intCast(frame.layout.card.y + @as(i32, @intCast(frame.layout.card.height)) - 3);
        picture.* = std.hash.Wyhash.hash(0, canvas.pixels[row * canvas.stride ..][0..canvas.stride]);
    }
    try testing.expect(pictures[0] != pictures[1]);
}

test "during playback a line crosses over to the name and back" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, played, 0);
    var state = played;
    state.view = named("t", "a", 7);
    try testing.expectEqual(0, (try step(&scene, state, 1000)).?.panel.change);
    try testing.expectEqual(1, (try tick(&scene, state, 1200)).panel.change);
    try testing.expectEqual(0, (try step(&scene, played, 2000)).?.panel.change);
}

test "the content follows the view" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var state = paused;
    state.view = .waiting;
    try testing.expectEqualStrings(text.get(.en, .waiting), (try step(&scene, state, 0)).?.panel.content.status.text);
    state.view = singing("words", "", 0);
    try testing.expectEqualStrings("", (try step(&scene, state, 1)).?.panel.content.lyric.translation.?);
    state.view = singing("words", null, 0);
    try testing.expectEqual(null, (try step(&scene, state, 2)).?.panel.content.lyric.translation);
}

test "a transparent background blurs only the bar, takes the pointer as the card does, and switches back" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const glass = (try step(&scene, paused, 0)).?;
    try testing.expectEqual(1, glass.blur().len);
    var clear = paused;
    clear.style.opacity = 0;
    const bare = (try step(&scene, clear, 1000)).?;
    try testing.expectEqual(0, bare.blur().len);
    try testing.expectEqual(glass.layout, bare.layout);
    scene.pointerAt(bare.layout.card.center());
    _ = try step(&scene, clear, 2000);
    const open = try tick(&scene, clear, 2100);
    // The bar alone is glass.
    try testing.expectEqual(1, open.blur().len);
    try testing.expectEqual(38, open.blur()[0].rect.height);
    try testing.expectEqual(Action.drag, scene.button(bare.layout.card.center(), overlay.left_button, true).?);
    try testing.expectEqual(2, (try step(&scene, paused, 3000)).?.blur().len);
}

test "a new size keeps the card as wide for its size, under the pointer that turns the wheel" {
    var scene = try hovering(paused);
    defer scene.deinit();
    const before = scene.last.?.layout.card;
    const middle_before = @as(f64, @floatFromInt(scene.last.?.layout.surface.x)) + before.center().x;
    var state = paused;
    state.style.size = default_size + 2;
    state.notice = .{ .size = default_size + 2 };
    const first = (try step(&scene, state, 3000)).?;
    try testing.expectApproxEqAbs(@as(f64, @floatFromInt(before.width)) * (default_size + 2) / default_size, @as(f64, @floatFromInt(first.layout.card.width)), 2);
    state.style.size = default_size + 4;
    state.notice = .{ .size = default_size + 4 };
    const second = (try step(&scene, state, 3100)).?;
    try testing.expectApproxEqAbs(@as(f64, @floatFromInt(before.width)) * (default_size + 4) / default_size, @as(f64, @floatFromInt(second.layout.card.width)), 2);
    try testing.expectApproxEqAbs(middle_before, @as(f64, @floatFromInt(second.layout.surface.x)) + second.layout.card.center().x, 1);
}

test "blur that goes and comes back between two pictures is sent again, once" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try tick(&scene, paused, 0);
    scene.redraw();
    _ = try tick(&scene, paused, 1000);
    try testing.expectEqual(null, try step(&scene, paused, 2000));
}

test "a new size is one picture" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, paused, 0);
    var state = paused;
    state.style.size = default_size + 2;
    state.notice = .{ .size = default_size + 2 };
    try testing.expect(!(try step(&scene, state, 100)).?.animate);
    try testing.expectEqual(null, try step(&scene, state, 116));
}

test {
    _ = @import("lock_tests.zig");
    _ = @import("card_tests.zig");
    _ = @import("width_tests.zig");
    _ = @import("notice_tests.zig");
}

test "another font or language is a new picture, though nothing else changed" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, paused, 0);
    try testing.expectEqual(null, try step(&scene, paused, 1000));
    scene.setLanguage(.zh_tw);
    try testing.expect(try step(&scene, paused, 2000) != null);
    try testing.expectEqual(null, try step(&scene, paused, 3000));
}

/// The colour of the pixel at a place in logical pixels.
pub fn pixelAt(canvas: types.Canvas, x: f64, y: f64) u32 {
    const column: usize = @trunc(x * canvas.scale);
    const row: usize = @trunc(y * canvas.scale);
    return std.mem.bytesAsSlice(u32, canvas.pixels[row * canvas.stride ..])[column];
}
