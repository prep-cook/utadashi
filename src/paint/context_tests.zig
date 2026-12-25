//! The card with the previous and the next line, drawn into memory and read back.

const std = @import("std");
const c = @import("c");
const types = @import("types");
const tokens = @import("tokens.zig");
const paint = @import("paint.zig");

const Painter = paint.Painter;
const Spots = paint.Spots;
const testing = std.testing;

/// Buffer pixels per logical pixel.
const scale = 2;
const size = (types.Style{}).size;
/// Characters that fill their square, so that the space seen between rows can be measured.
const words = "国国国国";
/// More rows than a card has.
const rows_max = 2 * 2 * 2;
/// A pixel over this in a channel is ink rather than card.
const bright = tokens.channel_max / 2;
/// Wider than any card here.
const unbounded = std.math.maxInt(u16);
/// A premultiplied pixel, by channel.
const Argb = packed struct(u32) { blue: u8, green: u8, red: u8, alpha: u8 };

/// Rows of ink, in buffer pixels from the top of the card.
const Bands = struct {
    rows: [rows_max][2]usize = undefined,
    count: usize = 0,
    height: usize,
    /// The ink of each row holds some in the accent.
    sung: [rows_max]bool = @splat(false),

    /// Between the ink of row `above` and the next.
    fn gap(self: Bands, above: usize) f64 {
        return @floatFromInt(self.rows[above + 1][0] - self.rows[above][1]);
    }
};

fn panelOf(previous: []const u8, translation: ?[]const u8, next: []const u8) types.Panel {
    var style = tokens.told_apart;
    style.size = size;
    return .{
        .style = style,
        .context = .{ .previous = previous, .next = next },
        .content = .{ .lyric = .{ .text = words, .sung = .{ .to = words.len, .fraction = 1 }, .translation = translation } },
    };
}

fn layOut(painter: *Painter, panel: types.Panel, max_width: u32) Spots {
    const sizes = painter.prepare(panel, max_width);
    const width: f64 = @floatFromInt(sizes.card.width);
    const height: f64 = @floatFromInt(sizes.card.height);
    const leaving: ?paint.Rect = if (sizes.leaving) |old| .{ .x = 0, .y = 0, .width = @floatFromInt(old.width), .height = @floatFromInt(old.height) } else null;
    return .around(.{ .card = .{ .x = 0, .y = 0, .width = width, .height = height }, .leaving = leaving }, 0, paint.barWidth(panel), std.math.inf(f64), null);
}

/// The pixels of the panel as its painter last prepared it. The caller frees them.
fn render(painter: *Painter, panel: types.Panel, spots: Spots) ![]align(@alignOf(u32)) u8 {
    const width: u32 = @round(spots.surface.width * scale);
    const height: u32 = @round(spots.surface.height * scale);
    const stride = width * @sizeOf(u32);
    const data = try testing.allocator.alignedAlloc(u8, .of(u32), stride * height);
    painter.draw(.{ .pixels = data, .width = width, .height = height, .stride = stride, .scale = scale }, panel, spots);
    return data;
}

/// Draws the panel as its painter last prepared it and finds the rows of ink.
fn draw(painter: *Painter, panel: types.Panel, spots: Spots) !Bands {
    const width: u32 = @round(spots.surface.width * scale);
    const data = try render(painter, panel, spots);
    defer testing.allocator.free(data);
    const pixels = std.mem.bytesAsSlice(u32, data);
    const card = spots.cardAt(panel.change);
    const metrics: tokens.Metrics = .of(panel.style);
    // Inside the card's edge, which is light too.
    const left: usize = @trunc((card.x + metrics.pad_x) * scale);
    const right: usize = @trunc((card.x + card.width - metrics.pad_x) * scale);
    const top: usize = @trunc(card.y * scale);
    var bands: Bands = .{ .height = @trunc(card.height * scale) };
    var inked = false;
    const edge: usize = @trunc(tokens.rim * scale);
    for (edge..bands.height - edge) |y| {
        var ink = false;
        var sung = false;
        for (pixels[(top + y) * width ..][left..right]) |pixel| {
            const color: Argb = @bitCast(pixel);
            if (color.green < bright) continue;
            ink = true;
            if (color.red < bright) sung = true;
        }
        if (ink) {
            if (!inked) bands.rows[bands.count] = .{ y, y };
            bands.rows[bands.count][1] = y + 1;
            bands.sung[bands.count] = bands.sung[bands.count] or sung;
        } else if (inked) bands.count += 1;
        inked = ink;
    }
    if (inked) bands.count += 1;
    return bands;
}

fn show(painter: *Painter, panel: types.Panel) !Bands {
    return draw(painter, panel, layOut(painter, panel, unbounded));
}

test "the translation is nearer its line than the next one, and the card weighs the same above and below" {
    var painter: Painter = .init();
    defer painter.deinit();
    const bands = try show(&painter, panelOf(words, words, words));
    try testing.expectEqual(4, bands.count);
    try testing.expect(bands.gap(1) < bands.gap(0));
    try testing.expect(bands.gap(1) < bands.gap(2));
    // As much is seen above the line as under its translation.
    try testing.expectApproxEqAbs(bands.gap(0), bands.gap(2), 2);
    const top: f64 = @floatFromInt(bands.rows[0][0]);
    const bottom: f64 = @floatFromInt(bands.height - bands.rows[3][1]);
    try testing.expectApproxEqAbs(top, bottom, 3);
    // The previous and the next line are never sung.
    try testing.expectEqualSlices(bool, &.{ false, true, false, false }, bands.sung[0..4]);
}

test "without translations the line stands evenly between its neighbours" {
    var painter: Painter = .init();
    defer painter.deinit();
    const bands = try show(&painter, panelOf(words, null, words));
    try testing.expectEqual(3, bands.count);
    try testing.expectApproxEqAbs(bands.gap(0), bands.gap(1), 2);
    const translated = try show(&painter, panelOf(words, words, words));
    try testing.expect(bands.height < translated.height);
}

test "an empty row keeps its room, and a line without a translation stands between its neighbours" {
    var painter: Painter = .init();
    defer painter.deinit();
    const all = try show(&painter, panelOf(words, words, words));
    const first = try show(&painter, panelOf("", words, words));
    try testing.expectEqual(all.height, first.height);
    try testing.expectEqualSlices([2]usize, all.rows[1..4], first.rows[0..3]);
    const last = try show(&painter, panelOf(words, words, ""));
    try testing.expectEqual(all.height, last.height);
    try testing.expectEqualSlices([2]usize, all.rows[0..3], last.rows[0..3]);
    const bare = try show(&painter, panelOf(words, "", words));
    try testing.expectEqual(all.height, bare.height);
    try testing.expectEqual(3, bare.count);
    try testing.expectEqualDeep(all.rows[0], bare.rows[0]);
    try testing.expectEqualDeep(all.rows[3], bare.rows[2]);
    try testing.expectApproxEqAbs(bare.gap(0), bare.gap(1), 3);
}

test "a long neighbour widens the card up to its greatest width, where it is cut and stays" {
    var painter: Painter = .init();
    defer painter.deinit();
    const long = "a next line that goes on and on, far longer than the widest card could ever hold";
    const short = layOut(&painter, panelOf("", null, words), 601);
    const wider = layOut(&painter, panelOf("", null, "a next line wider than the line"), 2000);
    try testing.expect(wider.card.width > short.card.width);
    for ([_]types.Panel{ panelOf("", null, long), panelOf(long, null, "") }) |panel| {
        const spots = layOut(&painter, panel, 601);
        try testing.expect(spots.card.width > 500 and spots.card.width <= 520);
        const metrics: tokens.Metrics = .of(panel.style);
        const cut = if (panel.context.?.next.len > 0) &painter.current.after else &painter.current.before;
        // Within the view, a row is neither scrolled nor faded.
        try testing.expect(cut.width() <= spots.card.width - 2 * metrics.pad_x);
        try testing.expect(std.mem.endsWith(u8, std.mem.span(c.pango_layout_get_text(cut.layout)), "…"));
    }
}

test "a card without a line has the height of a lyric card, its rows in the middle" {
    var painter: Painter = .init();
    defer painter.deinit();
    const translated = layOut(&painter, panelOf(words, words, words), 2000).card.height;
    const single = layOut(&painter, panelOf(words, null, words), 2000).card.height;
    var panel = panelOf("", null, "");
    panel.content = .{ .status = .{ .text = words } };
    try testing.expectEqual(translated, layOut(&painter, panel, 2000).card.height);
    panel.content = .{ .song = .{ .title = .{ .text = words } } };
    try testing.expectEqual(single, layOut(&painter, panel, 2000).card.height);
    panel.content = .{ .song = .{ .title = .{ .text = words }, .below = .{ .text = words } } };
    try testing.expectEqual(translated, layOut(&painter, panel, 2000).card.height);
    // Where the line and its translation stand, so nothing jumps at a break.
    const bands = try show(&painter, panel);
    try testing.expectEqual(2, bands.count);
    const all = try show(&painter, panelOf(words, words, words));
    try testing.expectEqualSlices([2]usize, all.rows[1..3], bands.rows[0..2]);
}

/// Prepares and renders `panel`, `change` of the way into it.
fn at(painter: *Painter, panel: types.Panel, change: f32) ![]align(@alignOf(u32)) u8 {
    var moving = panel;
    moving.change = change;
    return render(painter, moving, layOut(painter, moving, unbounded));
}

fn expectSame(expected: []align(@alignOf(u32)) u8, actual: []align(@alignOf(u32)) u8) !void {
    defer testing.allocator.free(actual);
    try testing.expectEqualSlices(u8, expected, actual);
}

test "the neighbours cross over with the line, also from an interrupted change" {
    // Rows of one width each, so that all these cards are of one size.
    const old = panelOf("一一一一", "二二二二", "三三三三");
    var new = panelOf("四四四四", "五五五五", "六六六六");
    new.content.lyric.text = "七七七七";
    var third = panelOf("八八八八", "九九九九", "十十十十");
    third.content.lyric.text = "百百百百";
    for ([_]f32{ 0.1, 0.9 }) |interrupted| {
        var painter: Painter = .init();
        defer painter.deinit();
        const before = try at(&painter, old, 1);
        defer testing.allocator.free(before);
        // All four rows leave from where they stood.
        try expectSame(before, try at(&painter, new, 0));
        // Half way both pictures are faint.
        var moving = new;
        moving.change = 0.5;
        try testing.expectEqual(0, (try draw(&painter, moving, layOut(&painter, moving, unbounded))).count);
        // What shows more goes on from where it was: the old rows early, the new ones late.
        const seen = try at(&painter, new, interrupted);
        defer testing.allocator.free(seen);
        try expectSame(seen, try at(&painter, third, 0));
    }
}
