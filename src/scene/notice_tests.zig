//! What a notice, such as the size while the wheel turns, does to what it covers.

const std = @import("std");
const types = @import("types");
const session = @import("session");
const tests = @import("tests.zig");
const scenes = @import("scene.zig");

const Scene = scenes.Scene;
const State = scenes.State;
const step = tests.step;
const testing = std.testing;

const size = (types.Style{}).size;
const covered = [_]session.View{
    .waiting,
    .{ .lyric = .{ .line = 0, .text = "words", .sung = .{} } },
    .{ .song = .{ .title = "t", .artist = "a", .countdown = 7 } },
    .{ .searching = .{ .title = "t", .artist = "a" } },
};

test "a notice is as bright over one thing as over another" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    for (covered, 0..) |view, i| {
        var state = tests.paused;
        state.view = view;
        const now: f64 = @floatFromInt(1000 * i);
        const plain = (try step(&scene, state, now)).?;
        state.notice = .{ .size = size };
        const told = (try step(&scene, state, now + 500)).?;
        try testing.expectEqual(0xffffff, try brightest(&scene, told));
        // It stands in a card as high as the one it covers.
        try testing.expectEqual(plain.layout.card.height, told.layout.card.height);
    }
}

/// The strongest colour of any pixel.
fn brightest(scene: *Scene, frame: scenes.Frame) !u24 {
    const canvas = try tests.canvasFor(frame);
    defer testing.allocator.free(canvas.pixels);
    scene.draw(canvas, frame);
    var result: u24 = 0;
    for (std.mem.bytesAsSlice(u32, canvas.pixels)) |pixel| result = @max(result, @as(u24, @truncate(pixel)));
    return result;
}

test "a countdown covered by a notice draws nothing and wakes nothing" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    var current: session.Session = .init(testing.allocator);
    defer current.deinit();
    const sequence = (try current.follow(.{ .title = "t", .artist = "a" })).?;
    const lines = [_]types.Line{.{ .start = 60_000, .end = 65_000, .text = "words" }};
    try testing.expect(current.deliver(sequence, .{ .lyrics = .{ .arena = .{}, .lines = &lines } }));

    var state = tests.paused;
    state.playing = true;
    const before: session.Instant = .{ .now = 1000, .position = 11_000, .rate = 1 };
    const uncovered = current.show(before);
    state.view = uncovered.view;
    _ = try step(&scene, state, 1000);
    try testing.expectEqual(2000, scenes.nextSeen(uncovered, current.notice(1000), 1000).?);

    _ = current.resize(size, 1, false, 1000);
    const ends = 1000 + current.notice(1000).?.left;
    try testing.expect(ends > 2000);
    const shown = current.show(before);
    state.notice = shown.notice;
    _ = try step(&scene, state, 1000);
    try testing.expectEqual(ends, scenes.nextSeen(shown, current.notice(1000), 1000).?);
    // Woken by something else after a number has passed.
    const later = current.show(.{ .now = 2100, .position = 12_100, .rate = 1 });
    try testing.expect(later.view.song.countdown.? < state.view.song.countdown.?);
    state.view = later.view;
    try testing.expectEqual(null, try step(&scene, state, 2100));
    // Gone, the notice leaves the number it is by now.
    state.notice = null;
    try testing.expectEqualStrings(" · 48 s", (try step(&scene, state, 2500)).?.panel.content.song.title.tail);
}
