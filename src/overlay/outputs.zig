//! The monitors the compositor reports, and which one the panel belongs on.

const std = @import("std");
const c = @import("c");

pub const Output = struct {
    proxy: *c.wl_output,
    /// The registry's number for it, which is how its removal is announced.
    global: u32,
    /// Such as "HDMI-A-1". Owned by the overlay.
    name: []const u8 = "",
    scale: u32 = 1,
    /// Tells the size below. Null where the compositor cannot do it.
    logical: ?*c.zxdg_output_v1 = null,
    /// The logical width, which `wl_output` cannot give: it has only the mode in physical
    /// pixels and the scale rounded up. Null until told.
    width: ?u32 = null,
    /// The first `wl_output.done` arrived, so the fields above are complete.
    ready: bool = false,
    /// Mode, scale or rotation changed since the last `wl_output.done`.
    changed: bool = false,
};

pub const Choice = union(enum) {
    /// No monitor is connected.
    nothing,
    /// The compositor picks, usually the monitor in use.
    compositor,
    output: *Output,
};

/// The preferred monitor whenever it is there; otherwise stay where the panel is.
pub fn choose(outputs: []const *Output, preferred: []const u8, current: ?*Output) Choice {
    var fallback: ?*Output = null;
    for (outputs) |output| {
        if (!output.ready) continue;
        if (preferred.len > 0 and std.mem.eql(u8, output.name, preferred)) return .{ .output = output };
        if (fallback == null or output == current) fallback = output;
    }
    const other = fallback orelse return .nothing;
    if (preferred.len == 0 and current == null) return .compositor;
    return .{ .output = other };
}

/// Where a panel on no monitor would be shown. Where the compositor would choose,
/// that is the first one.
pub fn expected(outputs: []const *Output, preferred: []const u8, last: ?*Output) ?*Output {
    switch (choose(outputs, preferred, last)) {
        .output => |output| return output,
        .nothing => return null,
        .compositor => {},
    }
    for (outputs) |output| {
        if (output.ready) return output;
    }
    return null;
}

/// The monitor after `current`, wrapping around. Null when there is no other.
pub fn next(outputs: []const *Output, current: *Output) ?*Output {
    const start = std.mem.findScalar(*Output, outputs, current).?;
    for (1..outputs.len) |step| {
        const output = outputs[(start + step) % outputs.len];
        if (output.ready) return output;
    }
    return null;
}

/// Whether there are two monitors the panel can be on.
pub fn several(outputs: []const *Output) bool {
    var ready: usize = 0;
    for (outputs) |output| ready += @intFromBool(output.ready);
    return ready > 1;
}

fn named(name: []const u8, ready: bool) Output {
    return .{ .proxy = undefined, .global = 0, .name = name, .ready = ready };
}

test "the preferred monitor wins and is returned to" {
    var a = named("A", true);
    var b = named("B", true);
    try std.testing.expectEqual(Choice{ .output = &b }, choose(&.{ &a, &b }, "B", null));
    try std.testing.expectEqual(Choice{ .output = &a }, choose(&.{&a}, "B", null));
    try std.testing.expectEqual(Choice{ .output = &b }, choose(&.{ &a, &b }, "B", &a));
}

test "without the preferred monitor the panel stays where it is" {
    var a = named("A", true);
    var b = named("B", true);
    try std.testing.expectEqual(Choice{ .output = &b }, choose(&.{ &a, &b }, "C", &b));
    try std.testing.expectEqual(Choice{ .output = &b }, choose(&.{ &a, &b }, "", &b));
}

test "no preference leaves the first choice to the compositor" {
    var a = named("A", true);
    try std.testing.expectEqual(Choice.compositor, choose(&.{&a}, "", null));
}

test "no monitor, or one still being announced, means waiting" {
    var a = named("A", false);
    try std.testing.expectEqual(Choice.nothing, choose(&.{}, "A", null));
    try std.testing.expectEqual(Choice.nothing, choose(&.{&a}, "A", null));
}

test "the next monitor wraps around and is never the same one" {
    var a = named("A", true);
    var b = named("B", false);
    var d = named("D", true);
    try std.testing.expectEqual(&d, next(&.{ &a, &b, &d }, &a));
    try std.testing.expectEqual(&a, next(&.{ &a, &b, &d }, &d));
    try std.testing.expectEqual(null, next(&.{ &a, &b }, &a));
}

test "one monitor is not several, and one still being announced does not count" {
    var a = named("A", true);
    var b = named("B", false);
    var d = named("D", true);
    try std.testing.expect(!several(&.{ &a, &b }));
    try std.testing.expect(several(&.{ &a, &b, &d }));
}
