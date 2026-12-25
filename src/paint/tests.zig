//! Whole frames, drawn into memory and read back.

const std = @import("std");
const c = @import("c");
const types = @import("types");
const tokens = @import("tokens.zig");
const paint = @import("paint.zig");

const Painter = paint.Painter;
const Spots = paint.Spots;

test "clear glass asks for no blur, and a change of material changes the answer" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("MMMMMMMM", .{});
    panel.hovered = true;
    const spots = layOut(&painter, panel, 2000);
    for (std.enums.values(types.Material)) |material| {
        panel.style.material = material;
        const blur = paint.blurShapes(panel, spots);
        try std.testing.expectEqual(material != .clear, blur.card != null);
        try std.testing.expectEqual(material != .clear, blur.bar != null);
    }
}

/// A premultiplied pixel, by channel.
const Argb = packed struct(u32) { blue: u8, green: u8, red: u8, alpha: u8 };

/// Three quarters of a channel: more red than the accent or its tint have, less than the text.
const split = tokens.channel_max - tokens.channel_max / 2 / 2;
/// All but opaque.
pub const solid = tokens.channel_max - 2 * 2;

/// A canvas with the pixels it owns.
pub const TestFrame = struct {
    canvas: types.Canvas,

    fn init(spots: Spots, scale: f64) !TestFrame {
        const width: u32 = @round(spots.surface.width * scale);
        const height: u32 = @round(spots.surface.height * scale);
        const stride = width * @sizeOf(u32);
        const data = try std.testing.allocator.alignedAlloc(u8, .of(u32), stride * height);
        // What a reused buffer holds; a frame has to overwrite all of it.
        @memset(data, tokens.channel_max / 2);
        return .{ .canvas = .{ .pixels = data, .width = width, .height = height, .stride = stride, .scale = scale } };
    }

    pub fn deinit(self: TestFrame) void {
        std.testing.allocator.free(self.canvas.pixels);
    }

    fn pixel(self: TestFrame, x: usize, y: usize) u32 {
        const row = self.canvas.pixels[y * self.canvas.stride ..];
        return std.mem.bytesAsSlice(u32, row)[x];
    }

    pub fn alpha(self: TestFrame, x: f64, y: f64) u32 {
        return @as(Argb, @bitCast(self.pixel(@trunc(x * self.canvas.scale), @trunc(y * self.canvas.scale)))).alpha;
    }

    /// The first and last column, within `shape`, that holds a pixel `wanted` accepts.
    fn columns(self: TestFrame, shape: paint.Shape, wanted: *const fn (u32) bool) ?[2]usize {
        var found: ?[2]usize = null;
        const top: usize = @trunc(shape.y * self.canvas.scale);
        const left: usize = @trunc(shape.x * self.canvas.scale);
        for (top..top + @as(usize, @trunc(shape.height * self.canvas.scale))) |y| {
            for (left..left + @as(usize, @trunc(shape.width * self.canvas.scale))) |x| {
                if (!wanted(self.pixel(x, y))) continue;
                const range = found orelse .{ x, x };
                found = .{ @min(range[0], x), @max(range[1], x) };
            }
        }
        return found;
    }
};

/// Solid ink of the accent or its tint: green without the red.
fn isSung(pixel: u32) bool {
    const color: Argb = @bitCast(pixel);
    return color.alpha >= solid and color.green > split and color.red < split;
}

/// Solid ink of the unsung text: bright all over.
fn isUnsung(pixel: u32) bool {
    const color: Argb = @bitCast(pixel);
    return color.alpha >= solid and color.green > split and color.red > split;
}

pub fn lyric(text: []const u8, sung: types.Sung) types.Panel {
    return .{ .style = tokens.told_apart, .content = .{ .lyric = .{ .text = text, .sung = sung } } };
}

fn translated(text: []const u8, translation: []const u8) types.Panel {
    return .{ .style = tokens.told_apart, .content = .{ .lyric = .{ .text = text, .sung = .{}, .translation = translation } } };
}

fn status(text: []const u8) types.Panel {
    return .{ .content = .{ .status = .{ .text = text } } };
}

pub fn testFrame(painter: *Painter, panel: types.Panel, scale: f64) !TestFrame {
    const spots = layOut(painter, panel, std.math.maxInt(u16));
    const frame: TestFrame = try .init(spots, scale);
    painter.draw(frame.canvas, panel, spots);
    return frame;
}

fn cardOf(painter: *Painter, panel: types.Panel) paint.Shape {
    return paint.blurShapes(panel, layOut(painter, panel, std.math.maxInt(u16))).card.?;
}

/// Far from every side of the output.
const far = std.math.maxInt(u16);

/// Prepares the panel and places it with the card in the middle of a large output.
pub fn layOut(painter: *Painter, panel: types.Panel, max_width: u32) Spots {
    const sizes = painter.prepare(panel, max_width);
    const bar = paint.barWidth(panel);
    return .around(.{ .card = centred(sizes.card), .leaving = if (sizes.leaving) |size| centred(size) else null }, far - bar / 2, bar, std.math.inf(f64), null);
}

fn centred(size: types.Size) paint.Rect {
    const width: f64 = @floatFromInt(size.width);
    const height: f64 = @floatFromInt(size.height);
    return .{ .x = far - width / 2, .y = far - @floor(height / 2), .width = width, .height = height };
}

test "the width follows the longer row up to the maximum, and the height follows the rows" {
    var painter: Painter = .init();
    defer painter.deinit();
    const short = layOut(&painter, lyric("Hi there, a line", .{}), 2000);
    const long = layOut(&painter, lyric("夜明けの街を歩く and keep on walking", .{}), 2000);
    try std.testing.expect(long.surface.width > short.surface.width);
    try std.testing.expectEqual(short.surface.height, long.surface.height);
    const two = layOut(&painter, translated("Hi", "a translation much longer than its line, by far"), 2000);
    try std.testing.expect(two.surface.width > short.surface.width);
    try std.testing.expect(two.surface.height > short.surface.height);
    // A line without a translation in a translated song keeps the row.
    try std.testing.expectEqual(two.surface.height, layOut(&painter, translated("Hi", ""), 2000).surface.height);
    // A state without a song: the height of a lyric, not the width of the translation before it.
    const waiting = layOut(&painter, status("waiting"), 2000);
    try std.testing.expectEqual(two.surface.height, waiting.surface.height);
    try std.testing.expect(waiting.surface.width < two.surface.width);
    try std.testing.expectEqual(500, layOut(&painter, lyric("夜明けの街を歩く and keep on walking", .{}), 500).surface.width);
    const none = lyric("", .{});
    try std.testing.expectEqual(paint.barWidth(none) + 2 * tokens.margin_x, layOut(&painter, none, 2000).surface.width);
}

test "one row has as much room above as below, two are spaced as designed" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("MMMM", .{});
    panel.style.size = 44;
    try std.testing.expectEqual(57 + 2 * 16, cardOf(&painter, panel).height);
    var two = translated("MMMM", "translation");
    two.style.size = 44;
    try std.testing.expectEqual(15 + 57 + 28 + 18, cardOf(&painter, two).height);
}

test "a frame shows the sung part in the accent, from the reading start, softly joined" {
    var painter: Painter = .init();
    defer painter.deinit();
    for ([_]struct { text: []const u8, len: usize, rtl: bool }{
        .{ .text = "MMMMMMMM", .len = 8, .rtl = false },
        .{ .text = "שששששששש", .len = 16, .rtl = true },
    }) |case| {
        const panel = lyric(case.text, .{ .to = case.len, .fraction = 0.5 });
        const frame = try testFrame(&painter, panel, 1.5);
        defer frame.deinit();
        const card = cardOf(&painter, panel);
        const sung = frame.columns(card, isSung).?;
        const unsung = frame.columns(card, isUnsung).?;
        const middle = frame.canvas.width / 2;
        if (case.rtl) {
            try std.testing.expect(sung[0] >= middle - 3 and unsung[1] <= middle + 3);
        } else {
            try std.testing.expect(sung[1] <= middle + 3 and unsung[0] >= middle - 3);
        }
    }
}

test "the sung stretch goes from the accent to its tint" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("████████", .{ .to = 24, .fraction = 1 });
    panel.style.accent = 0x00c000;
    const frame = try testFrame(&painter, panel, 1);
    defer frame.deinit();
    const card = cardOf(&painter, panel);
    const y: usize = @trunc(card.y + card.height / 2);
    const start = frame.pixel(@trunc(card.x + 45), y);
    const end = frame.pixel(@trunc(card.x + card.width - 45), y);
    // Toward white: the end has more red.
    try std.testing.expect(start >> 16 & 0xff < 30);
    try std.testing.expect(end >> 16 & 0xff > 80);
}

test "a long line keeps the word being sung on screen and fades where it is cut" {
    var painter: Painter = .init();
    defer painter.deinit();
    const text = "MMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMM";
    const panel = lyric(text, .{ .to = text.len, .fraction = 1 });
    const spots = layOut(&painter, panel, 400);
    const frame: TestFrame = try .init(spots, 1);
    defer frame.deinit();
    painter.draw(frame.canvas, panel, spots);
    const card = paint.blurShapes(panel, spots).card.?;
    const columns = frame.columns(card, isSung).?;
    const view_left: usize = @trunc(card.x + 29);
    const view_right: usize = @trunc(card.x + card.width - 29);
    // The end of the line is in view and whole; the left end is cut, so no solid ink there.
    try std.testing.expect(columns[1] > view_right - 30);
    try std.testing.expect(columns[0] > view_left + 6);
    try std.testing.expect(columns[1] < view_right);
}

test "a translation too wide scrolls in step with its line" {
    var painter: Painter = .init();
    defer painter.deinit();
    const long = "MMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMM";
    var frames: [3]TestFrame = undefined;
    for (&frames, [_]f32{ 0, 0.5, 1 }) |*frame, fraction| {
        var panel = translated("MMMM", long);
        panel.content.lyric.sung = .{ .to = 4, .fraction = fraction };
        const spots = layOut(&painter, panel, 400);
        frame.* = try .init(spots, 1);
        painter.draw(frame.canvas, panel, spots);
    }
    defer for (frames) |frame| frame.deinit();
    const card = paint.blurShapes(translated("MMMM", long), layOut(&painter, translated("MMMM", long), 400)).card.?;
    const row: usize = @trunc(card.y + card.height - 18 - 4);
    const bytes = frames[0].canvas.stride;
    const rows = [3][]const u8{
        frames[0].canvas.pixels[row * bytes ..][0..bytes],
        frames[1].canvas.pixels[row * bytes ..][0..bytes],
        frames[2].canvas.pixels[row * bytes ..][0..bytes],
    };
    try std.testing.expect(!std.mem.eql(u8, rows[0], rows[1]));
    try std.testing.expect(!std.mem.eql(u8, rows[1], rows[2]));
}

test "with no opacity there is nothing but the text and its shadow" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("MMMM", .{});
    panel.style.opacity = 0;
    const frame = try testFrame(&painter, panel, 1);
    defer frame.deinit();
    const spots = layOut(&painter, panel, 2000);
    try std.testing.expectEqual(null, paint.blurShapes(panel, spots).card);
    try std.testing.expectEqual(null, painter.card_pane);
    const top: f64 = tokens.margin_top + tokens.bar_height + tokens.bar_gap;
    // Where the hairline, the card's fill and its shadow would be.
    for ([_][2]f64{ .{ tokens.margin_x + 40, top }, .{ tokens.margin_x + 2, top + 30 }, .{ tokens.margin_x - 4, top + 30 } }) |point| {
        try std.testing.expectEqual(0, frame.alpha(point[0], point[1]));
    }
    var ink: usize = 0;
    for (std.mem.bytesAsSlice(u32, frame.canvas.pixels)) |pixel| ink += @intFromBool(pixel >> 24 > 0);
    try std.testing.expect(ink > 1000);
}

test "the background is more solid where nothing blurs it" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("", .{});
    panel.style.material = .frosted;
    var alphas: [2]u32 = undefined;
    for (&alphas, [_]bool{ true, false }) |*alpha, blurred| {
        panel.blurred = blurred;
        const frame = try testFrame(&painter, panel, 1);
        defer frame.deinit();
        const card = cardOf(&painter, panel);
        alpha.* = frame.alpha(card.x + 20, card.y + card.height - 8);
    }
    // 0.7 laid twice.
    try std.testing.expectApproxEqAbs(232, @as(f64, @floatFromInt(alphas[0])), 1);
    try std.testing.expectApproxEqAbs(224, @as(f64, @floatFromInt(alphas[1])), 1);
}

test "the shapes to blur are the card and the bar while it shows" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("MMMMMMMM", .{});
    const spots = layOut(&painter, panel, 2000);
    const rest = paint.blurShapes(panel, spots);
    try std.testing.expectEqual(null, rest.bar);
    try std.testing.expectEqual(@round(panel.style.size * 0.55), rest.card.?.radius);
    try std.testing.expectEqual(tokens.margin_x, rest.card.?.x);
    panel.hovered = true;
    const hovered = paint.blurShapes(panel, spots);
    try std.testing.expectEqual(tokens.margin_top, hovered.bar.?.y);
    try std.testing.expectEqual(tokens.bar_radius, hovered.bar.?.radius);
    try std.testing.expectEqual(tokens.bar_gap, hovered.card.?.y - hovered.bar.?.y - hovered.bar.?.height);
    try std.testing.expectEqual(rest.card, hovered.card);
}

test "card edges fall on whole pixels at every scale" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("MMMMMMM", .{});
    panel.style.opacity = 1;
    for ([_]f64{ 1, 1.25, 1.5, 2 }) |scale| {
        const frame = try testFrame(&painter, panel, scale);
        defer frame.deinit();
        const card = cardOf(&painter, panel);
        // Halfway down, clear of the corners.
        const y: usize = @trunc((card.y + card.height / 2) * scale);
        const left: usize = @round(card.x * scale);
        const right: usize = @round((card.x + card.width) * scale);
        // Solid from the first pixel of the card to its last, and only shadow outside.
        try std.testing.expectEqual(255, frame.pixel(left, y) >> 24);
        try std.testing.expectEqual(255, frame.pixel(right - 1, y) >> 24);
        try std.testing.expect(frame.pixel(left - 1, y) >> 24 < 100);
        try std.testing.expect(frame.pixel(right, y) >> 24 < 100);
    }
}

test "a line change crosses over, and the card's width eases from one line to the other" {
    var painter: Painter = .init();
    defer painter.deinit();
    const short = lyric("MMMMMM", .{});
    var long = lyric("MMMMMMMMMMMMMMMM", .{});
    const narrow = cardOf(&painter, short).width;
    _ = layOut(&painter, short, 2000);

    long.change = 0;
    const spots = layOut(&painter, long, 2000);
    const start = try testFrame(&painter, long, 1);
    defer start.deinit();
    // The surface already holds the wider card; what is painted is still the old one.
    try std.testing.expectEqual(narrow, paint.blurShapes(long, spots).card.?.width);
    var still: Painter = .init();
    defer still.deinit();
    const before: TestFrame = try .init(spots, 1);
    defer before.deinit();
    _ = still.prepare(short, far);
    var alone_there = spots;
    alone_there.card = spots.leaving.?;
    alone_there.leaving = null;
    alone_there.from = null;
    still.draw(before.canvas, short, alone_there);
    // The old line is cut where its own card would show all of it, and nothing differs.
    for (before.canvas.pixels, start.canvas.pixels) |a, b| try std.testing.expect(@max(a, b) - @min(a, b) <= 1);

    long.change = 0.5;
    const halfway = paint.blurShapes(long, spots).card.?.width;
    const wide = spots.surface.width - 2 * tokens.margin_x;
    // Most of the way at half the time, coming to rest.
    try std.testing.expectApproxEqAbs(narrow + (wide - narrow) * 0.875, halfway, 1);

    long.change = 1;
    const after = try testFrame(&painter, long, 1);
    defer after.deinit();
    var fresh: Painter = .init();
    defer fresh.deinit();
    const alone = try testFrame(&fresh, long, 1);
    defer alone.deinit();
    try std.testing.expectEqualSlices(u8, alone.canvas.pixels, after.canvas.pixels);
}

test "a card that gains or loses a row changes its height on the way, about one centre" {
    var painter: Painter = .init();
    defer painter.deinit();
    var two = lyric("MMMM", .{});
    two.content.lyric.translation = "t";
    var one = lyric("MMMMMMMM", .{});
    const tall = cardOf(&painter, two);
    const low = cardOf(&painter, one).height;
    _ = layOut(&painter, two, 2000);
    one.change = 0;
    const spots = layOut(&painter, one, 2000);
    var last = tall.height;
    for ([_]f32{ 0, 0.3, 0.7 }) |change| {
        one.change = change;
        const card = paint.blurShapes(one, spots).card.?;
        try std.testing.expect(card.height <= last and card.height > low);
        // Two cards at rest on whole pixels can be half a one apart.
        try std.testing.expectApproxEqAbs(tall.y + tall.height / 2, card.y + card.height / 2, 0.5);
        last = card.height;
    }
}

test "the surface does not narrow until the line change is over" {
    var painter: Painter = .init();
    defer painter.deinit();
    const long = layOut(&painter, lyric("MMMMMMMMMMMMMMMM", .{}), 2000);
    var short = lyric("MMMMMM", .{});
    short.change = 0.5;
    try std.testing.expectEqual(long.surface, layOut(&painter, short, 2000).surface);
    short.change = 1;
    try std.testing.expect(layOut(&painter, short, 2000).surface.width < long.surface.width);
}

test "a line change keeps the masks of both lines, and the new line follows playback" {
    var painter: Painter = .init();
    defer painter.deinit();
    const first = try testFrame(&painter, translated("first line", "one"), 1);
    defer first.deinit();
    var panel = translated("second line", "two");
    panel.content.lyric.sung = .{ .to = 11, .fraction = 0 };
    panel.change = 0.5;
    const early = try testFrame(&painter, panel, 1);
    defer early.deinit();
    const old = painter.previous.line.glyphs.?.mask.pixels.ptr;
    const new = painter.current.line.glyphs.?.mask.pixels.ptr;
    try std.testing.expect(painter.previous.translation.holds("one"));
    panel.content.lyric.sung.fraction = 1;
    panel.change = 0.55;
    const late = try testFrame(&painter, panel, 1);
    defer late.deinit();
    try std.testing.expectEqual(old, painter.previous.line.glyphs.?.mask.pixels.ptr);
    try std.testing.expectEqual(new, painter.current.line.glyphs.?.mask.pixels.ptr);
    try std.testing.expect(!std.mem.eql(u8, early.canvas.pixels, late.canvas.pixels));
}

test "the same words again cross over too" {
    var painter: Painter = .init();
    defer painter.deinit();
    const sung = lyric("la la", .{ .to = 5, .fraction = 1 });
    _ = layOut(&painter, sung, 2000);
    var again = lyric("la la", .{});
    again.change = 0;
    _ = layOut(&painter, again, 2000);
    try std.testing.expectEqual(1, painter.previous.sung.fraction);
    // The same frame asked for twice does not swap the lines back.
    _ = layOut(&painter, again, 2000);
    try std.testing.expectEqual(1, painter.previous.sung.fraction);
}

test "the first line has nothing to cross over from" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("Hi", .{});
    panel.change = 0;
    const spots = layOut(&painter, panel, 2000);
    try std.testing.expect(!painter.previous.live);
    try std.testing.expectEqual(spots, layOut(&painter, panel, 2000));
}

test "the bar fades and its buttons answer the pointer" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("", .{});
    panel.hovered = true;
    const rect = paint.buttons(panel, layOut(&painter, panel, 2000)).get(.later).?;
    var alphas: [5]u32 = undefined;
    for (&alphas, [_]struct { shown: ?f32, pointed: ?types.Pointed }{
        .{ .shown = 0, .pointed = null },
        .{ .shown = 0.5, .pointed = null },
        .{ .shown = null, .pointed = null },
        .{ .shown = null, .pointed = .{ .button = .later } },
        .{ .shown = null, .pointed = .{ .button = .later, .pressed = true } },
    }) |*alpha, case| {
        panel.hovered = case.shown == null;
        panel.bar = case.shown;
        panel.pointed = case.pointed;
        const frame = try testFrame(&painter, panel, 1);
        defer frame.deinit();
        // A pixel of the button that no icon stroke touches.
        alpha.* = frame.alpha(rect.x + rect.width / 2, rect.y + 2);
    }
    // Only the card's shadow is there while the bar is not.
    try std.testing.expect(alphas[0] < 20);
    for (alphas[0 .. alphas.len - 1], alphas[1..]) |weaker, stronger| try std.testing.expect(stronger > weaker);
}

test "a fading bar fades its filled button with it" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("", .{});
    panel.pointed = .{ .button = .later, .pressed = true };
    panel.bar = 0.05;
    const spots = layOut(&painter, panel, 2000);
    const frame: TestFrame = try .init(spots, 1);
    defer frame.deinit();
    painter.draw(frame.canvas, panel, spots);
    panel.hovered = true;
    const rect = paint.buttons(panel, spots).get(.later).?;
    try std.testing.expect(frame.alpha(rect.x + rect.width / 2, rect.y + 2) < 30);
}

test "the lone lock is there only under the pointer and fades as the bar does" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = lyric("", .{});
    panel.locked = true;
    panel.hovered = true;
    const spots = layOut(&painter, panel, 2000);
    const rect = paint.buttons(panel, spots).get(.lock).?;
    var alphas: [3]u32 = undefined;
    for (&alphas, [_]f32{ 0, 0.5, 1 }) |*alpha, shown| {
        panel.bar = shown;
        const frame = try testFrame(&painter, panel, 1);
        defer frame.deinit();
        alpha.* = frame.alpha(rect.x + 4, rect.y + rect.height / 2);
    }
    try std.testing.expect(alphas[0] < 20);
    try std.testing.expect(alphas[1] > alphas[0] + 30 and alphas[2] > alphas[1] + 30);
}

test "the lyric of a line without a translation is centred in the card that keeps the row" {
    var painter: Painter = .init();
    defer painter.deinit();
    const panel = translated("\u{2588}\u{2588}\u{2588}\u{2588}", "");
    const frame = try testFrame(&painter, panel, 1);
    defer frame.deinit();
    const card = cardOf(&painter, panel);
    const x: usize = @trunc(card.x + card.width / 2);
    var first: ?usize = null;
    var last: usize = 0;
    var y: usize = @trunc(card.y);
    while (y < @as(usize, @trunc(card.y + card.height))) : (y += 1) {
        // A few columns, because letters are spaced apart.
        for (x - 8..x + 8) |column| {
            if (isUnsung(frame.pixel(column, y))) break;
        } else continue;
        first = first orelse y;
        last = y;
    }
    const above = @as(f64, @floatFromInt(first.?)) - card.y;
    const below = card.y + card.height - @as(f64, @floatFromInt(last + 1));
    try std.testing.expectApproxEqAbs(above, below, 3);
}

test "a card is of even width, so that every one has its centre in the same place" {
    var painter: Painter = .init();
    defer painter.deinit();
    for ([_][]const u8{ "i", "ii", "iii", "Mi", "a line of some words", "another, longer line of more words!" }) |text| {
        for ([_]u32{ 301, 2000 }) |maximum| {
            try std.testing.expectEqual(0, @mod(painter.prepare(lyric(text, .{}), maximum).card.width, 2));
        }
    }
}

/// How many pixels of the panel's frame have anything on them.
fn inkedPixels(painter: *Painter, panel: types.Panel, max_width: u32, scale: f64) !usize {
    const spots = layOut(painter, panel, max_width);
    const frame: TestFrame = try .init(spots, scale);
    defer frame.deinit();
    painter.draw(frame.canvas, panel, spots);
    var count: usize = 0;
    for (std.mem.bytesAsSlice(u32, frame.canvas.pixels)) |pixel| count += @intFromBool(@as(Argb, @bitCast(pixel)).alpha > 0);
    return count;
}

test "a line wider than a mask can be is drawn all the way along" {
    var painter: Painter = .init();
    defer painter.deinit();
    const long: [types.line_chars_max]u8 = @splat('W');
    // The largest size at twice the scale, with nothing behind the text.
    var panel = lyric(long[0..100], .{ .to = 100, .fraction = 0.5 });
    panel.style.size = 96;
    panel.style.opacity = 0;
    // Every stretch of the same letters looks alike, so the middle of a short line is the measure.
    const expected: f64 = @floatFromInt(try inkedPixels(&painter, panel, 1728, 2));
    panel.content.lyric.text = &long;
    panel.content.lyric.sung.to = long.len;
    for ([_]f32{ 0.1, 0.5, 0.501, 0.9, 0.5 }) |fraction| {
        panel.content.lyric.sung.fraction = fraction;
        try std.testing.expectApproxEqRel(expected, @as(f64, @floatFromInt(try inkedPixels(&painter, panel, 1728, 2))), 0.1);
    }
    for ([_]f32{ 0, 1 }) |fraction| {
        panel.content.lyric.sung.fraction = fraction;
        try std.testing.expect(@as(f64, @floatFromInt(try inkedPixels(&painter, panel, 1728, 2))) > expected / 2);
    }
}

test "a title too long ends in an ellipsis, with the state after it whole" {
    var painter: Painter = .init();
    defer painter.deinit();
    const letters: [100]u8 = @splat('W');
    const title = letters ++ " - A";
    var frames: [2]TestFrame = undefined;
    for (&frames, [_][]const u8{ " · searching", " · no lyrics" }) |*frame, tail| {
        const panel: types.Panel = .{ .content = .{ .status = .{ .text = title, .tail = tail } } };
        const spots = layOut(&painter, panel, 1152);
        frame.* = try .init(spots, 1);
        painter.draw(frame.canvas, panel, spots);
        const shaped = std.mem.span(c.pango_layout_get_text(painter.current.line.layout));
        try std.testing.expect(std.mem.endsWith(u8, shaped, tail));
        try std.testing.expect(std.mem.endsWith(u8, shaped[0 .. shaped.len - tail.len], "…"));
        try std.testing.expect(painter.current.line.width() <= spots.card.width);
        // Drawn again, during a change and after it, it is the same.
        _ = layOut(&painter, panel, 1152);
        try std.testing.expectEqualStrings(shaped, std.mem.span(c.pango_layout_get_text(painter.current.line.layout)));
    }
    defer for (frames) |frame| frame.deinit();
    try std.testing.expect(!std.mem.eql(u8, frames[0].canvas.pixels, frames[1].canvas.pixels));
}

test "a status that fits is left as it is, and a title of any length is bounded" {
    var painter: Painter = .init();
    defer painter.deinit();
    _ = layOut(&painter, .{ .content = .{ .status = .{ .text = "t - a", .tail = " · searching" } } }, 1152);
    try std.testing.expectEqualStrings("t - a · searching", std.mem.span(c.pango_layout_get_text(painter.current.line.layout)));
    const huge: [100_000]u8 = @splat('W');
    _ = layOut(&painter, .{ .content = .{ .status = .{ .text = &huge, .tail = " · searching" } } }, 1_000_000);
    const shaped = std.mem.span(c.pango_layout_get_text(painter.current.line.layout));
    try std.testing.expectEqual(types.line_chars_max + " · searching".len, shaped.len);
}
