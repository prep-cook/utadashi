//! The lock of a locked panel shows by itself for a while, so that it can be found.

const std = @import("std");
const tests = @import("tests.zig");
const scenes = @import("scene.zig");

const Scene = scenes.Scene;
const step = tests.step;
const tick = tests.tick;
const paused = tests.paused;
const testing = std.testing;

const locked: scenes.State = blk: {
    var state = tests.paused;
    state.locked = true;
    break :blk state;
};

test "a panel just locked shows its lock for 3 s with no frame in between, then fades it" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, paused, 0);
    try testing.expectEqual(null, scene.due(0));

    const fresh = (try step(&scene, locked, 1000)).?;
    try testing.expectEqual(1, fresh.panel.bar.?);
    try testing.expectEqual(2, fresh.blur().len);
    try testing.expect(!fresh.animate and !fresh.panel.hovered);
    try testing.expectEqual(4000, scene.due(1000).?);
    try testing.expectEqual(null, try step(&scene, locked, 2000));
    try testing.expectEqual(null, try step(&scene, locked, 3999));

    // Once the time has come there is nothing left to wait for.
    try testing.expectEqual(null, scene.due(4000));
    try testing.expect((try step(&scene, locked, 4000)).?.animate);
    try testing.expectEqual(0.5, (try tick(&scene, locked, 4050)).panel.bar.?);
    const gone = try tick(&scene, locked, 4100);
    try testing.expectEqual(0, gone.panel.bar.?);
    try testing.expectEqual(1, gone.blur().len);
    try testing.expectEqual(null, scene.due(4100));
}

test "a panel locked from the start shows its lock, and not again each time it comes back" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    try testing.expectEqual(1, (try step(&scene, locked, 0)).?.panel.bar.?);
    try testing.expectEqual(3000, scene.due(0).?);
    _ = try step(&scene, locked, 3000);
    _ = try tick(&scene, locked, 3100);
    scene.reset();
    try testing.expectEqual(0, (try step(&scene, locked, 10000)).?.panel.bar.?);
    try testing.expectEqual(null, scene.due(10000));

    // Locked while the panel was off the screen, it shows when the panel is back.
    var other: Scene = .init(testing.allocator, .en);
    defer other.deinit();
    _ = try step(&other, paused, 0);
    other.reset();
    try testing.expectEqual(1, (try step(&other, locked, 5000)).?.panel.bar.?);
}

test "hidden and shown again, the lock stays for what is left of the 3 s" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, locked, 0);
    scene.reset();
    const back = (try step(&scene, locked, 1100)).?;
    try testing.expectEqual(1, back.panel.bar.?);
    try testing.expect(!back.animate);
    try testing.expectEqual(3000, scene.due(1100).?);
    try testing.expectEqual(0.5, (try tick(&scene, locked, 3050)).panel.bar.?);
}

test "locked again while hidden, the lock shows for 3 s from when it is seen" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, locked, 0);
    scene.reset();
    scene.noteLock(false);
    scene.noteLock(true);
    try testing.expectEqual(1, (try step(&scene, locked, 5500)).?.panel.bar.?);
    try testing.expectEqual(8500, scene.due(5500).?);
}

test "the 3 s run from the picture that got on screen" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    // The compositor had no room for it.
    _ = try scene.compose(locked, 0);
    try testing.expectEqual(null, scene.due(0));
    _ = try step(&scene, locked, 2000);
    try testing.expectEqual(5000, scene.due(2000).?);
}

test "a late frame finds the lock as far gone as the time says" {
    for ([_]f64{ 3025, 4200 }, [_]f32{ 0.75, 0 }) |late, shown| {
        var scene: Scene = .init(testing.allocator, .en);
        defer scene.deinit();
        _ = try step(&scene, locked, 0);
        try testing.expectEqual(shown, (try tick(&scene, locked, late)).panel.bar.?);
    }
}

test "unlocked while the lock fades, no part of the bar shows" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const fresh = (try step(&scene, locked, 0)).?;
    try testing.expectEqual(0.5, (try tick(&scene, locked, 3050)).panel.bar.?);
    try testing.expectEqual(0, (try tick(&scene, paused, 3051)).panel.bar.?);

    // Nor when it was the pointer that had shown it.
    _ = try step(&scene, locked, 10_000);
    _ = try step(&scene, locked, 13_000);
    _ = try tick(&scene, locked, 13_100);
    scene.pointerAt(fresh.layout.input[0].?.center());
    _ = try step(&scene, locked, 14_000);
    _ = try tick(&scene, locked, 14_100);
    scene.pointerLeft();
    _ = try step(&scene, locked, 15_000);
    try testing.expectEqual(0.5, (try tick(&scene, locked, 15_050)).panel.bar.?);
    const unlocked = try tick(&scene, paused, 15_051);
    try testing.expectEqual(0, unlocked.panel.bar.?);
    try testing.expect(!unlocked.animate);
}

test "the pointer coming to a lock that shows by itself leaves it as it is" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const fresh = (try step(&scene, locked, 0)).?;
    scene.pointerAt(fresh.layout.input[0].?.center());
    const hovered = (try step(&scene, locked, 2950)).?;
    try testing.expectEqual(1, hovered.panel.bar.?);
    try testing.expect(!hovered.animate);
    try testing.expectEqual(null, try step(&scene, locked, 3050));
}

test "the pointer on the lock keeps it past the 3 s, and a click on it unlocks" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    const fresh = (try step(&scene, locked, 0)).?;
    const lock = fresh.layout.input[0].?;
    scene.pointerAt(lock.center());
    try testing.expect((try step(&scene, locked, 1000)).?.panel.hovered);
    try testing.expectEqual(null, try step(&scene, locked, 3000));
    try testing.expectEqual(scenes.Action{ .button = .lock }, tests.click(&scene, scene.pointer.?).?);
    // Under the pointer the bar opens in the lock's place without going away first.
    try testing.expectEqual(1, (try step(&scene, paused, 3500)).?.panel.bar.?);
}

test "unlocked from elsewhere, the lock goes without the whole bar showing" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, locked, 0);
    const unlocked = (try step(&scene, paused, 1000)).?;
    try testing.expectEqual(0, unlocked.panel.bar.?);
    try testing.expect(!unlocked.animate);
    try testing.expectEqual(null, scene.due(1000));
}

test "unlocked and locked again before the next picture, the lock that is there gets its 3 s" {
    var scene: Scene = .init(testing.allocator, .en);
    defer scene.deinit();
    _ = try step(&scene, locked, 0);
    scene.noteLock(false);
    scene.noteLock(true);
    try testing.expectEqual(null, try step(&scene, locked, 16));
    try testing.expectEqual(3016, scene.due(16).?);
    try testing.expect((try step(&scene, locked, 3016)).?.animate);
    try testing.expectEqual(0, (try tick(&scene, locked, 3116)).panel.bar.?);
}
