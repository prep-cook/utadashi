//! The list of the song's lines, by what it answers and shows.

const std = @import("std");
const types = @import("types");
const overlay = @import("overlay");
const paint = @import("paint");
const scenes = @import("scene.zig");
const tests = @import("tests.zig");
const Lines = scenes.Lines;

const testing = std.testing;

/// Thirty lines, every third one blank: twenty rows.
const lyrics = made: {
    var lines: [30]types.Line = undefined;
    for (&lines, 0..) |*line, index| line.* = .{ .start = index * 1000, .end = index * 1000 + 900, .text = if (index % 3 == 2) " \t" else std.fmt.comptimePrint("line {d}", .{index}) };
    break :made lines;
};

fn opened(line: ?usize) !Lines {
    var result: Lines = .{};
    _ = (try result.begin(testing.allocator, .{ .lines = &lyrics, .line = line, .started = if (line) |shown| shown + 1 else 0, .number = 7, .language = .en, .dark = true })).?;
    return result;
}

/// The middle of the row `slot` rows down, from the corner of the list.
fn row(slot: usize) overlay.Point {
    return .{ .x = 60, .y = 47 + 28 * @as(f64, @floatFromInt(slot)) + 14 };
}

fn press(on: *Lines, code: u32, now: types.Ms) ?Lines.Answer {
    return on.take(.{ .button = .{ .code = code, .pressed = true } }, now);
}

test "it is as wide as the design and as high as its rows, nine at most" {
    var on: Lines = .{};
    defer on.close();
    const many = (try on.begin(testing.allocator, .{ .lines = &lyrics, .line = null, .started = 0, .number = 0, .language = .en, .dark = true })).?;
    try testing.expectEqual(types.Size{ .width = 360, .height = 303 }, types.Size{ .width = many.card.width, .height = many.card.height });
    try testing.expect(many.card.x > 0 and many.card.y > 0 and many.size.width > many.card.width);
    const few = (try on.begin(testing.allocator, .{ .lines = lyrics[0..4], .line = null, .started = 0, .number = 0, .language = .en, .dark = true })).?;
    try testing.expectEqual(4 + 34 + 9 + 3 * 28 + 4, few.card.height);
    // Nothing to choose from, nothing to open.
    try testing.expectEqual(null, try on.begin(testing.allocator, .{ .lines = lyrics[2..3], .line = null, .started = 0, .number = 0, .language = .en, .dark = true }));
    try testing.expect(!on.open);
}

test "a row is the line it shows, whatever blank lines come before it" {
    var on = try opened(null);
    defer on.close();
    try testing.expectEqual(20, on.texts.len);
    on.presented(120, 0);
    // Rows 0, 1, 2, 3 are lines 0, 1, 3, 4.
    _ = on.take(.{ .pointer = row(3) }, 0);
    try testing.expectEqualDeep(Lines.Answer{ .choose = 4 }, press(&on, overlay.left_button, 1000).?);
}

test "it opens with the line shown now in the middle row, within the ends" {
    for ([_]struct { ?usize, usize }{
        // Line 15 is row 10.
        .{ 15, 6 }, .{ 0, 0 }, .{ 6, 0 }, .{ 9, 2 }, .{ 28, 11 }, .{ null, 0 },
        // A blank line has no row: the last one before it is line 13, row 9.
        .{ 14, 5 },
    }) |case| {
        var on = try opened(case[0]);
        defer on.close();
        try testing.expectEqual(case[1], on.top);
    }
}

test "in a wait that shows no line it opens around the last one sung, with no mark" {
    var on: Lines = .{};
    defer on.close();
    _ = (try on.begin(testing.allocator, .{ .lines = &lyrics, .line = null, .started = 16, .number = 7, .language = .en, .dark = true })).?;
    try testing.expectEqual(6, on.top);
    try testing.expectEqual(null, on.now);
}

test "dismissed by the compositor it keeps nothing" {
    var on = try opened(0);
    try testing.expectEqual(null, on.take(.closed, 0));
    try testing.expect(!on.open and on.arena == null);
}

test "the wheel goes three rows a notch and stops at the ends, the highlight staying under the pointer" {
    var on = try opened(null);
    defer on.close();
    on.presented(120, 0);
    _ = on.take(.{ .pointer = row(1) }, 0);
    _ = on.take(.{ .wheel = -1 }, 0);
    try testing.expectEqual(3, on.top);
    try testing.expectEqual(4, on.at.?);
    _ = on.take(.{ .wheel = -100 }, 0);
    try testing.expectEqual(11, on.top);
    _ = on.take(.{ .wheel = 1 }, 0);
    try testing.expectEqual(8, on.top);
    _ = on.take(.{ .wheel = 100 }, 0);
    try testing.expectEqual(0, on.top);
}

test "the keys move the highlight, scroll it into view, and Enter chooses it" {
    var on = try opened(15);
    defer on.close();
    // From the line shown now.
    _ = on.take(.{ .key = .down }, 0);
    try testing.expectEqual(10, on.at.?);
    for (0..5) |_| _ = on.take(.{ .key = .down }, 0);
    try testing.expectEqual(15, on.at.?);
    try testing.expectEqual(7, on.top);
    _ = on.take(.{ .key = .home }, 0);
    try testing.expectEqual(0, on.top);
    _ = on.take(.{ .key = .up }, 0);
    try testing.expectEqual(0, on.at.?);
    _ = on.take(.{ .key = .end }, 0);
    try testing.expectEqual(11, on.top);
    try testing.expectEqualDeep(Lines.Answer{ .choose = 28 }, on.take(.{ .key = .enter }, 0).?);
    try testing.expectEqualDeep(Lines.Answer.close, on.take(.{ .key = .escape }, 0).?);
}

test "a press chooses as it goes down, but not in the first 400 ms of the picture" {
    var on = try opened(null);
    defer on.close();
    _ = on.take(.{ .pointer = row(1) }, 0);
    // Not drawn yet.
    try testing.expectEqual(null, press(&on, overlay.left_button, 100));
    on.presented(120, 1000);
    on.presented(120, 1300);
    try testing.expectEqual(null, press(&on, overlay.left_button, 1399));
    try testing.expectEqualDeep(Lines.Answer{ .choose = 1 }, press(&on, overlay.left_button, 1400).?);
    try testing.expectEqual(null, on.take(.{ .button = .{ .code = overlay.left_button, .pressed = false } }, 2000));
    // A right press closes it, and the heading takes no choice.
    try testing.expectEqualDeep(Lines.Answer.close, press(&on, overlay.right_button, 2000).?);
    _ = on.take(.{ .pointer = .{ .x = 60, .y = 20 } }, 2000);
    try testing.expectEqual(null, press(&on, overlay.left_button, 2000));
}

test "it is out of date with another song, other lyrics or another language, and not by the line" {
    var on = try opened(0);
    defer on.close();
    try testing.expect(on.follow(7, .en, true, 4));
    try testing.expectEqual(3, on.now.?);
    try testing.expectEqual(0, on.top);
    try testing.expect(!on.follow(8, .en, true, 4));
    try testing.expect(!on.follow(7, .zh_tw, true, 4));
}

test "it is drawn again for another highlight, row at the top, line, theme or scale, and for nothing else" {
    var on = try opened(0);
    defer on.close();
    try testing.expect(on.stale(120));
    on.presented(120, 0);
    _ = on.take(.{ .pointer = .{ .x = 60, .y = 20 } }, 0);
    try testing.expect(on.follow(7, .en, true, 0));
    try testing.expect(!on.stale(120));
    try testing.expect(on.stale(150));
    for ([_]overlay.PopupEvent{ .{ .pointer = row(2) }, .{ .wheel = -1 } }) |event| {
        _ = on.take(event, 0);
        try testing.expect(on.stale(120));
        on.presented(120, 0);
    }
    // Three rows down, the first two are out of sight.
    try testing.expect(on.follow(7, .en, true, 1));
    try testing.expect(!on.stale(120));
    try testing.expect(on.follow(7, .en, true, 9));
    try testing.expect(on.stale(120));
    on.presented(120, 0);
    try testing.expect(on.follow(7, .en, false, 9));
    try testing.expect(on.stale(120));
}

test "the picture has the menu's card, a highlight on its row and nothing beyond its shadow" {
    for ([_]f64{ 1, 1.25 }) |scale| for ([_]bool{ true, false }) |dark| {
        var on: Lines = .{};
        defer on.close();
        const outline = (try on.begin(testing.allocator, .{ .lines = &lyrics, .line = 0, .started = 1, .number = 0, .language = .en, .dark = dark })).?;
        _ = on.take(.{ .pointer = row(2) }, 0);
        const width: u32 = @round(@as(f64, @floatFromInt(outline.size.width)) * scale);
        const height: u32 = @round(@as(f64, @floatFromInt(outline.size.height)) * scale);
        const pixels = try testing.allocator.alignedAlloc(u8, .of(u32), width * height * 4);
        defer testing.allocator.free(pixels);
        @memset(pixels, 0x7f);
        const canvas: types.Canvas = .{ .pixels = pixels, .width = width, .height = height, .stride = width * 4, .scale = scale };
        on.draw(canvas);
        const x: f64 = @floatFromInt(outline.card.x);
        const y: f64 = @floatFromInt(outline.card.y);
        const card: u32 = if (dark) 0xff2c2c30 else 0xffffffff;
        try testing.expectEqual(card, tests.pixelAt(canvas, x + 250, y + row(1).y));
        try testing.expect(tests.pixelAt(canvas, x + 250, y + row(2).y) != card);
        // The scroll mark at the right.
        try testing.expect(tests.pixelAt(canvas, x + 353, y + 60) != card);
        try testing.expectEqual(0, tests.pixelAt(canvas, 0, 0));
    };
}

test "it opens under the card, 8 px off and centred on it, to go above where there is no room" {
    var scene = try tests.hovering(tests.paused);
    defer scene.deinit();
    const card = scene.last.?.layout.card;
    const from = scene.underCard().?;
    try testing.expectEqual(@as(f64, @floatFromInt(card.x)) + @as(f64, @floatFromInt(card.width)) / 2, from.at.x + paint.Lines.width / 2);
    try testing.expectEqual(@as(f64, @floatFromInt(card.y)) - 8, from.at.y);
    try testing.expectEqual(card.height + 16, from.beside.?.height);
    try testing.expect(!from.beside.?.up);
}
