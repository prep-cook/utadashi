//! Turns the time since an animation started into how far it has come.

const std = @import("std");
const tokens = @import("tokens.zig");

pub const Animation = enum { bar_fade, line_change };

pub const Progress = struct {
    /// 0 to 1.
    value: f32,
};

/// The part of its way a moving edge has gone at `value` of its time: fast at first
/// and coming to rest.
pub fn easeOut(value: f64) f64 {
    const left = 1 - std.math.clamp(value, 0, 1);
    return 1 - left * left * left;
}

/// `start` and `now` are milliseconds of one clock, with their fractions: a frame at
/// 240 Hz is 4.17 ms, and whole milliseconds would move it unevenly. For `Panel.bar`, a fade out shows
/// `1 - value`; to turn a fade around half way, start the new one as far in the past
/// as the old one still had to go.
pub fn progress(animation: Animation, start: f64, now: f64) Progress {
    const length: f64 = switch (animation) {
        .bar_fade => tokens.bar_fade_ms,
        .line_change => tokens.line_change_ms,
    };
    const passed = std.math.clamp(now - start, 0, length);
    return .{ .value = @floatCast(passed / length) };
}

test "a moving edge starts fast and comes to rest" {
    try std.testing.expectEqual(0, easeOut(0));
    try std.testing.expectEqual(0.875, easeOut(0.5));
    try std.testing.expectEqual(1, easeOut(1));
}

test "progress runs from 0 to 1 over the animation's length and then stops" {
    try std.testing.expectEqual(Progress{ .value = 0 }, progress(.bar_fade, 1000, 1000));
    try std.testing.expectEqual(Progress{ .value = 0.5 }, progress(.bar_fade, 1000, 1050));
    try std.testing.expectEqual(Progress{ .value = 1 }, progress(.bar_fade, 1000, 1100));
    try std.testing.expectEqual(Progress{ .value = 0.5 }, progress(.line_change, 1000, 1100));
    try std.testing.expectEqual(Progress{ .value = 1 }, progress(.line_change, 1000, 5000));
    try std.testing.expectEqual(Progress{ .value = 0 }, progress(.line_change, 1000, 900));
}
