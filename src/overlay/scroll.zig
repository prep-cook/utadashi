//! Adds up the vertical scrolling of a wheel or a touchpad into wheel steps.

const std = @import("std");

/// `axis_value120` counts a wheel step as 120.
const units_per_step = 120;
/// What compositors send as plain `axis` for one step of a wheel.
const axis_per_step = 15;

/// What one `wl_pointer.frame` carries, and what earlier ones left short of a step.
pub const Scroll = struct {
    /// Of this frame, in 120ths of a step, down positive as the protocol has it.
    stepped: i32 = 0,
    /// Of this frame, the plain `axis` distance.
    distance: f64 = 0,
    /// Short of a step, in 120ths, up positive.
    rest: f64 = 0,

    pub fn value120(self: *Scroll, value: i32) void {
        self.stepped += value;
    }

    pub fn discrete(self: *Scroll, steps: i32) void {
        self.stepped += steps * units_per_step;
    }

    pub fn axis(self: *Scroll, value: f64) void {
        self.distance += value;
    }

    /// Closes a frame and returns its steps, up positive. A wheel's own step events
    /// are what it says; without them the distance is what there is to add up.
    pub fn end(self: *Scroll) i32 {
        const down: f64 = if (self.stepped != 0)
            @floatFromInt(self.stepped)
        else
            self.distance * units_per_step / axis_per_step;
        self.stepped = 0;
        self.distance = 0;
        self.rest -= down;
        const steps: i32 = @trunc(self.rest / units_per_step);
        self.rest -= @floatFromInt(steps * units_per_step);
        return steps;
    }
};

const testing = std.testing;

test "a wheel's step events are counted once, not again as their distance" {
    var scroll: Scroll = .{};
    scroll.value120(-120);
    scroll.axis(-15);
    try testing.expectEqual(1, scroll.end());
    scroll.discrete(2);
    scroll.axis(30);
    try testing.expectEqual(-2, scroll.end());
}

test "fine scrolling adds up to the same steps" {
    var scroll: Scroll = .{};
    for (0..3) |_| {
        scroll.value120(-30);
        try testing.expectEqual(0, scroll.end());
    }
    scroll.value120(-30);
    try testing.expectEqual(1, scroll.end());
    // A touchpad has the distance alone.
    for (0..4) |_| {
        scroll.axis(3);
        try testing.expectEqual(0, scroll.end());
    }
    scroll.axis(3);
    try testing.expectEqual(-1, scroll.end());
    try testing.expectEqual(0, scroll.end());
}
