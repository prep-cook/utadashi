//! The window buttons on either side of a title bar, as `gtk-decoration-layout` writes them.

const std = @import("std");

pub const Button = enum { minimize, maximize, close };

/// One side from its left to its right, filled from the start.
pub const Side = [std.enums.values(Button).len]?Button;

pub const Layout = struct {
    left: Side = @splat(null),
    right: Side = @splat(null),
};

/// Where there is no setting.
pub const default: Layout = .{ .right = .{ .minimize, .maximize, .close } };

/// `text` is the left side, a colon and the right side, with names separated by commas. Without a
/// colon all of it is the left side. Other names, and a button named again, are passed over.
pub fn parse(text: []const u8) Layout {
    if (text.len == 0) return default;
    var layout: Layout = .{};
    var named = std.EnumSet(Button).empty;
    const colon = std.mem.findScalar(u8, text, ':') orelse text.len;
    take(&layout.left, text[0..colon], &named);
    take(&layout.right, text[@min(colon + 1, text.len)..], &named);
    return layout;
}

fn take(side: *Side, names: []const u8, named: *std.EnumSet(Button)) void {
    var each = std.mem.splitScalar(u8, names, ',');
    var count: usize = 0;
    while (each.next()) |name| {
        const found = std.meta.stringToEnum(Button, name) orelse continue;
        if (named.contains(found)) continue;
        named.insert(found);
        side[count] = found;
        count += 1;
    }
}

test "each side keeps the order of the setting" {
    try std.testing.expectEqualDeep(Layout{ .left = .{ .close, .minimize, .maximize } }, parse("close,minimize,maximize:icon"));
    try std.testing.expectEqualDeep(Layout{ .right = .{ .close, .maximize, null } }, parse(":close,maximize"));
    try std.testing.expectEqualDeep(Layout{ .left = .{ .close, null, null }, .right = .{ .maximize, .minimize, null } }, parse("close:maximize,minimize"));
}

test "other names are passed over" {
    try std.testing.expectEqualDeep(Layout{ .left = .{ .close, null, null }, .right = .{ .minimize, null, null } }, parse("icon,menu,close:spacer,appmenu,minimize,"));
    try std.testing.expectEqualDeep(Layout{}, parse("menu:"));
    try std.testing.expectEqualDeep(Layout{}, parse(":"));
}

test "an empty setting is the usual one" {
    try std.testing.expectEqualDeep(default, parse(""));
}

test "without a colon every button is on the left" {
    try std.testing.expectEqualDeep(Layout{ .left = .{ .close, .minimize, null } }, parse("close,minimize"));
}

test "a button named twice stands once, where it came first" {
    try std.testing.expectEqualDeep(Layout{ .left = .{ .close, .minimize, null }, .right = .{ .maximize, null, null } }, parse("close,minimize,close:minimize,maximize,maximize,close"));
}
