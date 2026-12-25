//! The label of a button, against the compositor of `pace_tests.zig`.

const std = @import("std");
const types = @import("types");
const overlay = @import("overlay.zig");
const pace = @import("pace_tests.zig");
const Desk = pace.Desk;

const testing = std.testing;

const spot: overlay.LabelSpot = .{ .size = .{ .width = 160, .height = 84 }, .x = 100, .y = -30, .look = 1 };

const Bar = struct {
    desk: Desk,
    /// How often a label was drawn.
    drawn: usize = 0,

    fn init(self: *Bar) !void {
        self.drawn = 0;
        try self.desk.init();
        self.desk.panel.globals.subcompositor = @ptrFromInt(@backingInt(pace.Proxy.other));
        pace.label = .{};
    }

    fn draw(self: *Bar, _: types.Canvas) void {
        self.drawn += 1;
    }

    /// The next refresh, with this label.
    fn show(self: *Bar, wanted: ?overlay.LabelSpot) !void {
        try testing.expect(self.desk.panel.hasRoom());
        _ = try self.desk.panel.setLabel(wanted, self, draw);
        try self.desk.panel.present(pace.layout, &self.desk, Desk.paint);
        // As a compositor does with what has been replaced.
        for (&self.desk.panel.buffers.slots) |*slot| if (slot.*) |*buffer| {
            buffer.busy = false;
        };
        _ = pace.answer(.frame);
        try self.desk.settle();
    }
};

test "a label comes and goes with a picture of the panel, and moves nothing" {
    var bar: Bar = undefined;
    try bar.init();
    defer bar.desk.deinit();
    const before = pace.place;
    // There is no object for it before the first one.
    try bar.show(null);
    try testing.expectEqual(0, pace.made.get(.subsurface));
    const commits = pace.commits;
    try bar.show(spot);
    try testing.expectEqual(true, pace.label.attached);
    try testing.expectEqual([2]c_int{ 100, -30 }, pace.label.place);
    try testing.expectEqual(types.Size{ .width = 160, .height = 84 }, bar.desk.panel.label.?.buffers.slots[0].?.size);
    try bar.show(null);
    try testing.expectEqual(false, pace.label.attached);
    try testing.expectEqual(commits + 2, pace.commits);
    try testing.expectEqual(before, pace.place);
    try testing.expectEqual(1, pace.made.get(.subsurface));
}

test "a label is drawn once, told its place when it is another, and drawn again for another look, size or scale" {
    var bar: Bar = undefined;
    try bar.init();
    defer bar.desk.deinit();
    for (0..5) |_| try bar.show(spot);
    try testing.expectEqual(1, bar.drawn);
    try testing.expectEqual(1, pace.label.commits);
    try testing.expectEqual(1, pace.label.moves);
    // A line of another width takes the panel's surface elsewhere, and the button stays.
    var other = spot;
    other.x += 40;
    try bar.show(other);
    try testing.expectEqual(1, bar.drawn);
    try testing.expectEqual([2]c_int{ 140, -30 }, pace.label.place);
    other.look = 2;
    try bar.show(other);
    try testing.expectEqual(2, bar.drawn);
    other.size.width += 20;
    try bar.show(other);
    bar.desk.panel.label.?.buffers.slots[0].?.busy = false;
    bar.desk.panel.surface.?.scale = 240;
    try bar.show(other);
    try testing.expectEqual(4, bar.drawn);
}

test "a label whose buffers are all held goes at once and comes late, and holds back no picture of the panel" {
    var bar: Bar = undefined;
    try bar.init();
    defer bar.desk.deinit();
    var other = spot;
    // The compositor releases none of the three.
    for (1..4) |look| {
        other.look = look;
        try bar.show(other);
    }
    other.look = 4;
    try testing.expect(bar.desk.panel.hasRoom());
    try bar.show(other);
    // Gone, and not the name of another button.
    try testing.expectEqual(false, pace.label.attached);
    try testing.expectEqual(3, bar.drawn);
    bar.desk.panel.label.?.buffers.slots[0].?.busy = false;
    try bar.show(other);
    try testing.expectEqual(true, pace.label.attached);
    try testing.expectEqual(4, bar.drawn);
}

test "a label goes with the panel's surface, and is drawn anew on the next" {
    var bar: Bar = undefined;
    try bar.init();
    defer bar.desk.deinit();
    try bar.show(spot);
    bar.desk.panel.hide();
    try testing.expectEqual(null, bar.desk.panel.label);
    bar.desk.panel.show();
    try bar.desk.settle();
    bar.desk.configure(pace.monitor);
    try bar.show(spot);
    try testing.expectEqual(2, bar.drawn);
}

test "a compositor without subsurfaces shows no label" {
    var bar: Bar = undefined;
    try bar.init();
    defer bar.desk.deinit();
    bar.desk.panel.globals.subcompositor = null;
    try bar.show(spot);
    try testing.expectEqual(0, bar.drawn);
}
