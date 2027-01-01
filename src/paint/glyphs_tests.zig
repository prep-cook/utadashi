const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const blit = @import("blit.zig");
const glyphs = @import("glyphs.zig");
const Line = @import("line.zig").Line;

/// What `malloc` has given out, of glibc.
extern "c" fn mallinfo2() extern struct { arena: usize, ordblks: usize, smblks: usize, hblks: usize, hblkhd: usize, usmblks: usize, fsmblks: usize, uordblks: usize, fordblks: usize, keepcost: usize };

const Way = enum { ours, pangos };

/// The line from `at`, drawn either way.
fn drawn(way: Way, line: *Line, scale: f64, at: [2]f64, width: u32, height: u32) blit.Mask {
    const stride: u32 = @intCast(c.cairo_format_stride_for_width(c.CAIRO_FORMAT_A8, @intCast(width)));
    const mask: blit.Mask = .init(width, height, stride);
    const surface = c.cairo_image_surface_create_for_data(mask.pixels.ptr, c.CAIRO_FORMAT_A8, @intCast(width), @intCast(height), @intCast(stride)).?;
    defer c.cairo_surface_destroy(surface);
    const cr = c.cairo_create(surface).?;
    defer c.cairo_destroy(cr);
    c.cairo_translate(cr, at[0], at[1]);
    c.cairo_scale(cr, scale, scale);
    switch (way) {
        .ours => glyphs.draw(cr, line.layout, mask),
        .pangos => c.pango_cairo_show_layout(cr, line.layout),
    }
    c.cairo_surface_flush(surface);
    return mask;
}

/// The letters stand apart, as Cairo has two ways to draw where they meet.
fn spaced(family: []const u8, text: []const u8, size: f64) Line {
    var line: Line = .init();
    line.set(text, .{ .family = family, .size = size, .weight = c.PANGO_WEIGHT_MEDIUM, .tracking = size / 2 });
    return line;
}

/// Draws the line cut off on every side.
fn compare(line: *Line, scale: f64) !void {
    const width: u32 = @intFromFloat((line.width() - line.size) * scale);
    const height: u32 = @intFromFloat(line.size * scale);
    const at: [2]f64 = .{ -line.size / 2, -line.size / 2 };
    const ours = drawn(.ours, line, scale, at, width, height);
    defer ours.deinit();
    const pangos = drawn(.pangos, line, scale, at, width, height);
    defer pangos.deinit();
    var inked = false;
    var cut: usize = 0;
    for (0..height) |y| for (ours.row(y), pangos.row(y), 0..) |pixel, expected, x| {
        inked = inked or expected != 0;
        if (pixel == expected) continue;
        // Cairo leaves out the outermost row or column of some runs.
        try std.testing.expectEqual(0, expected);
        try std.testing.expect(besideInk(pangos, x, y));
        cut += 1;
    };
    try std.testing.expect(inked and cut <= width + height);
}

fn besideInk(mask: blit.Mask, x: usize, y: usize) bool {
    const row = mask.row(y);
    return (x > 0 and row[x - 1] != 0) or (x + 1 < row.len and row[x + 1] != 0) or
        (y > 0 and mask.row(y - 1)[x] != 0) or (y + 1 < mask.height and mask.row(y + 1)[x] != 0);
}

test "glyphs are drawn as Cairo draws them" {
    for ([_]f64{ 13, 26.6, 84 }) |size| for ([_]f64{ 1, 1.25, 2 }) |scale| {
        for ([_][]const u8{ "moonlight 夏日回音", "שלום Vg かな" }) |text| {
            var line = spaced("sans-serif", text, size);
            defer line.deinit();
            try compare(&line, scale);
        }
    };
}

test "a run stands where its own baseline is" {
    var line = spaced("sans-serif", "moonlight", 40);
    defer line.deinit();
    const attributes = c.pango_attr_list_copy(c.pango_layout_get_attributes(line.layout)).?;
    defer c.pango_attr_list_unref(attributes);
    const raised = c.pango_attr_rise_new(7 * c.PANGO_SCALE);
    raised.*.start_index = "moon".len;
    c.pango_attr_list_insert(attributes, raised);
    c.pango_layout_set_attributes(line.layout, attributes);
    try compare(&line, 1.25);
}

test "a family without a bold of its own is made bold" {
    var line = spaced("Made Bold", "moonlight 夏日", 40);
    defer line.deinit();
    try compare(&line, 1.25);
}

test "what is no plain outline is left to Pango" {
    // In colour, where there is a font for it, and in no font.
    var line = spaced("sans-serif", "月🎵光\u{10fffd}光", 40);
    defer line.deinit();
    try compare(&line, 1.25);
}

test "a letter does not take away from the one it lies over" {
    var line: Line = .init();
    defer line.deinit();
    line.set("moonlight", .{ .family = "sans-serif", .size = 40, .weight = c.PANGO_WEIGHT_MEDIUM, .tracking = -12 });
    const width: u32 = @intFromFloat(line.width());
    const ours = drawn(.ours, &line, 1, .{ 0, 0 }, width, 60);
    defer ours.deinit();
    const pangos = drawn(.pangos, &line, 1, .{ 0, 0 }, width, 60);
    defer pangos.deinit();
    for (ours.pixels, pangos.pixels) |pixel, least| try std.testing.expect(pixel >= least);
}

test "drawing leaves no glyphs behind" {
    if (!builtin.abi.isGnu()) return error.SkipZigTest;
    var line: Line = .init();
    defer line.deinit();
    const all: blit.Box = .{ .left = -1000, .top = -1000, .right = 1000, .bottom = 1000 };
    var before: usize = 0;
    for (0..40) |round| {
        // The fonts themselves are loaded by then.
        if (round == 8) before = mallinfo2().uordblks;
        var text: [8][3]u8 = undefined;
        for (&text, 0..) |*character, i| _ = try std.unicode.utf8Encode(@intCast(0x4e00 + round * text.len + i), character);
        line.set(@ptrCast(&text), .{ .family = "sans-serif", .size = 84, .weight = c.PANGO_WEIGHT_MEDIUM, .tracking = 0 });
        _ = line.glyphMask(1.25, all);
    }
    // 256 characters, of which one is some 7 KB as a picture.
    const kept = mallinfo2().uordblks -| before;
    try std.testing.expect(kept < 256 * 1024);
}
