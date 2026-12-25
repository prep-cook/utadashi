//! Where the panel is: on which monitor, and where on it.

const std = @import("std");
const types = @import("types");
const Overlay = @import("overlay.zig").Overlay;
const Output = @import("outputs.zig").Output;
const registry = @import("registry.zig");

test "a hidden panel moves to the next monitor for when it is shown" {
    const gpa = std.testing.allocator;
    var a: Output = .{ .proxy = undefined, .global = 0, .name = "A", .ready = true };
    var b: Output = .{ .proxy = undefined, .global = 1, .name = "B", .ready = true };
    var overlay: Overlay = .{ .gpa = gpa, .display = undefined, .registry = undefined, .placement = .{ .output = "", .hidden = true } };
    defer overlay.outputs.deinit(gpa);
    defer gpa.free(overlay.placement.output);
    try overlay.outputs.appendSlice(gpa, &.{ &a, &b });
    // Never shown and preferring none, it starts from the first.
    try overlay.moveToNextOutput();
    try std.testing.expectEqualStrings("B", overlay.placement.output);
    try overlay.moveToNextOutput();
    try std.testing.expectEqualStrings("A", overlay.placement.output);
    // Preferring none, it starts from where it was last shown.
    gpa.free(overlay.placement.output);
    overlay.placement.output = "";
    overlay.shown_on = &b;
    try overlay.moveToNextOutput();
    try std.testing.expectEqualStrings("A", overlay.placement.output);
    try std.testing.expect(overlay.placement.hidden and overlay.surface == null);
}

test "a monitor is listed and moved to by its name, and one that is gone is refused" {
    const gpa = std.testing.allocator;
    var a: Output = .{ .proxy = undefined, .global = 0, .name = "A", .ready = true };
    var unready: Output = .{ .proxy = undefined, .global = 1, .name = "B" };
    var d: Output = .{ .proxy = undefined, .global = 2, .name = "D", .ready = true };
    var overlay: Overlay = .{ .gpa = gpa, .display = undefined, .registry = undefined, .placement = .{ .output = "", .hidden = true } };
    defer overlay.outputs.deinit(gpa);
    defer gpa.free(overlay.placement.output);
    try overlay.outputs.appendSlice(gpa, &.{ &a, &unready, &d });
    try std.testing.expect(!try overlay.moveToOutput("B"));
    try std.testing.expect(!try overlay.moveToOutput("C"));
    try std.testing.expectEqualStrings("", overlay.placement.output);
    try std.testing.expect(try overlay.moveToOutput("D"));
    try std.testing.expectEqualStrings("D", overlay.placement.output);
    const listed = try overlay.listOutputs(gpa);
    defer gpa.free(listed.names);
    try std.testing.expectEqualDeep(&[_][]const u8{ "A", "D" }, listed.names);
    try std.testing.expectEqual(1, listed.current);
    overlay.preferNoOutput();
    try std.testing.expectEqualStrings("", overlay.placement.output);
}

test "the width is that of the output the panel is on, or would be shown on" {
    const gpa = std.testing.allocator;
    var a: Output = .{ .proxy = undefined, .global = 0, .name = "A", .ready = true, .width = 4096 };
    var b: Output = .{ .proxy = undefined, .global = 1, .name = "B", .ready = true };
    var overlay: Overlay = .{ .gpa = gpa, .display = undefined, .registry = undefined, .placement = .{ .output = "", .hidden = true } };
    defer overlay.outputs.deinit(gpa);
    defer gpa.free(overlay.placement.output);
    try overlay.outputs.appendSlice(gpa, &.{ &a, &b });
    const width = struct {
        fn of(it: *const Overlay) !?u32 {
            const listed = try it.listOutputs(testing.allocator);
            defer testing.allocator.free(listed.names);
            return listed.width;
        }
        const testing = std.testing;
    }.of;
    try std.testing.expectEqual(4096, try width(&overlay));
    // The compositor tells of another size.
    registry.logical_listener.logical_size.?(&a, null, 1920, 1080);
    try std.testing.expectEqual(1920, try width(&overlay));
    // Another output is chosen, whose size is still to come.
    try std.testing.expect(try overlay.moveToOutput("B"));
    try std.testing.expectEqual(null, try width(&overlay));
    registry.logical_listener.logical_size.?(&b, null, 1280, 720);
    try std.testing.expectEqual(1280, try width(&overlay));
}

test "the place is reset to the default, and the monitor, lock and hiding stay" {
    var overlay: Overlay = .{ .gpa = std.testing.allocator, .display = undefined, .registry = undefined, .placement = .{ .output = "B", .x = 0.1, .y = 0.2, .locked = true, .hidden = true } };
    overlay.resetPlace();
    try std.testing.expectEqualDeep(types.Placement{ .output = "B", .locked = true, .hidden = true }, overlay.placement);
}
