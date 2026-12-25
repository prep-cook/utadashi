//! The preview of the settings window: when it is drawn again, and that its card is the panel's.

const std = @import("std");
const testing = std.testing;
const link = @import("link");
const paint = @import("paint");
const preferences = @import("preferences");
const theme = @import("theme.zig");
const sample = @import("preview.zig").sample;
const usual = @import("tests_connection.zig").usual;
const Bench = @import("tests_window.zig").Bench;
const ui = @import("nanoui").ui;

/// How often the picture behind the panel, its blur and the panel were drawn.
fn expectDrawn(b: *const Bench, counts: [3]usize) !void {
    const preview = &b.window.preview;
    try testing.expectEqual(counts, [3]usize{ preview.behind.count, preview.blur.count, preview.panel.count });
}

test "the preview is drawn again only where it looks different" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    try expectDrawn(&b, .{ 1, 1, 1 });
    b.tester.moveTo(300, 420);
    b.tester.advance(1);
    var state = usual;
    state.locked = true;
    state.settings.script = .as_is;
    state.settings.sources[0].enabled = false;
    try b.tell(state);
    try expectDrawn(&b, .{ 1, 1, 1 });
    // Colours and transparency do not change what is blurred.
    state.settings.accent = 0x123456;
    try b.tell(state);
    state.settings.opacity = 0.3;
    try b.tell(state);
    try expectDrawn(&b, .{ 1, 1, 3 });
    state.blur_strength = 9;
    try b.tell(state);
    try expectDrawn(&b, .{ 1, 2, 4 });
    state.settings.context = true;
    try b.tell(state);
    try expectDrawn(&b, .{ 1, 3, 5 });
    state.settings.material = .clear;
    try b.tell(state);
    try testing.expect(!b.window.preview.blur.shown);
    // Nor is there a strength without a blur.
    state.blur_strength = 10;
    try b.tell(state);
    try expectDrawn(&b, .{ 1, 3, 6 });
    state.settings.material = .blurred;
    try b.tell(state);
    try testing.expect(b.window.preview.blur.shown);
    try expectDrawn(&b, .{ 1, 4, 7 });
    var bgra: [4]u8 = .{ 10, 200, 30, 255 };
    b.wallpaper = .{ .width = 1, .height = 1, .w = 1, .h = 1, .bgra = &bgra };
    b.tester.frame();
    try expectDrawn(&b, .{ 2, 5, 8 });
    try testing.expectEqualSlices(u8, &bgra, b.window.preview.behind.picture.bytes[0..4]);
    b.tester.theme = ui.Theme.dark_theme;
    b.tester.settle(0.5);
    try expectDrawn(&b, .{ 2, 5, 8 });
    b.tester.resize(900, 700);
    b.tester.settle(0.5);
    try expectDrawn(&b, .{ 3, 6, 9 });
    try testing.expectEqual(900, b.window.preview.behind.picture.width);
}

test "nanoui keeps no copies of the pictures that a drag has drawn" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    var state = usual;
    for (20..40) |size| {
        state.settings.size = @floatFromInt(size);
        try b.tell(state);
    }
    const preview = &b.window.preview;
    // The one it packed last may stay.
    const largest = @max(preview.behind.picture.bytes.len, preview.blur.picture.bytes.len, preview.panel.picture.bytes.len);
    try testing.expect(b.tester.text.images.kept_bytes <= largest);
}

test "the width, a fixed one and the output's width draw the preview again" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    var state = usual;
    // Beyond the sample, the widest width shows in the scale only, if at all.
    state.settings.width = 0.25;
    try b.tell(state);
    try testing.expectEqual(2, b.window.preview.panel.count);
    state.settings.fixed_width = true;
    try b.tell(state);
    try testing.expectEqual(3, b.window.preview.panel.count);
    state.output_width = 4096;
    try b.tell(state);
    try testing.expectEqual(4, b.window.preview.panel.count);
    // A width not told yet: the sample is fitted as it needs.
    state.output_width = null;
    try b.tell(state);
    try testing.expectEqual(5, b.window.preview.panel.count);
    try testing.expectEqual(1, b.window.preview.behind.count);
}

test "the sample translation is in the language of the window" {
    var b: Bench = undefined;
    var state = usual;
    state.settings.language = .zh_tw;
    try b.init(state);
    defer b.deinit();
    const panel = &b.window.preview.panel;
    var before = try testing.allocator.dupe(u8, panel.picture.bytes);
    defer testing.allocator.free(before);
    for ([_]preferences.Language{ .zh_cn, .en }) |language| {
        state.settings.language = language;
        try b.tell(state);
        try testing.expect(!std.mem.eql(u8, before, panel.picture.bytes));
        testing.allocator.free(before);
        before = try testing.allocator.dupe(u8, panel.picture.bytes);
    }
}

test "the preview of a very large window has a limited number of pixels" {
    var b: Bench = undefined;
    try b.init(usual);
    defer b.deinit();
    b.tester.resize(10_000, 700);
    const behind = &b.window.preview.behind.picture;
    try testing.expectEqual(theme.preview_side, behind.width);
    try testing.expect(behind.height < 200);
}

/// The card's left and top edge and its size, in pixels of the preview. The card is opaque
/// red, and nothing else in the picture is, so it is what bounds the red pixels.
fn cardEdges(b: *const Bench) struct { left: isize, top: isize, width: isize, height: isize } {
    const panel = &b.window.preview.panel;
    const pixels = std.mem.bytesAsSlice([4]u8, panel.picture.bytes);
    const red: [4]u8 = .{ 0, 0, 255, 255 };
    var left: usize = panel.picture.width;
    var right: usize = 0;
    var top: usize = panel.picture.height;
    var bottom: usize = 0;
    for (pixels, 0..) |pixel, i| {
        if (!std.meta.eql(pixel, red)) continue;
        const x = i % panel.picture.width;
        const y = i / panel.picture.width;
        left = @min(left, x);
        right = @max(right, x + 1);
        top = @min(top, y);
        bottom = @max(bottom, y + 1);
    }
    return .{ .left = @as(isize, @intCast(left)) + panel.x, .top = @as(isize, @intCast(top)) + panel.y, .width = @intCast(right - left), .height = @intCast(bottom - top) };
}

/// A card that is all red, so that its edges are found.
fn redCard() link.State {
    var state = usual;
    state.settings.opacity = 1;
    state.settings.background = 0xff0000;
    state.settings.material = .clear;
    return state;
}

test "the card of the preview has the shape of the panel's at every size, width and output" {
    var painter: paint.Painter = .init();
    defer painter.deinit();
    var b: Bench = undefined;
    var state = redCard();
    try b.init(state);
    defer b.deinit();
    // Null is the usual width, not fixed.
    for ([_]?f32{ null, 0.1, 0.24, 0.9 }) |width| {
        state.settings.width = width orelse (preferences.Settings{}).width;
        state.settings.fixed_width = width != null;
        for ([_]u32{ 1280, 1920, 4096 }) |output| {
            state.output_width = output;
            for ([_]f32{ 16, 40, 96 }) |size| {
                state.settings.size = size;
                try b.tell(state);
                var panel = sample(&state.settings, .en, state.blurs);
                const expected = painter.prepareOn(&panel, output).card;
                const scale = b.window.preview.scale;
                const card = cardEdges(&b);
                // A side that falls within a pixel leaves that one not quite red.
                for ([_]u32{ expected.width, expected.height }, [_]isize{ card.width, card.height }) |logical, pixels| {
                    try testing.expectApproxEqAbs(@as(f32, @floatFromInt(logical)) * scale, @as(f32, @floatFromInt(pixels)), 2);
                }
            }
        }
    }
}

test "the card of the preview grows with every size, and the largest just fits within the margins" {
    for ([_]bool{ false, true }) |context| {
        var b: Bench = undefined;
        var state = redCard();
        state.settings.context = context;
        try b.init(state);
        defer b.deinit();
        var height: isize = 0;
        for ([_]f32{ 16, 40, 56, 57, 95, 96 }) |size| {
            state.settings.size = size;
            try b.tell(state);
            const card = cardEdges(&b);
            try testing.expect(card.height > height);
            height = card.height;
        }
        const largest = cardEdges(&b);
        try testing.expect(largest.left >= theme.preview_margin - 1 and largest.top >= theme.preview_margin - 1);
        try testing.expect(largest.left <= theme.preview_margin + 2 or largest.top <= theme.preview_margin + 2);
    }
}
