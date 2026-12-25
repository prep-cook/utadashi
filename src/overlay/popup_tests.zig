//! The menu over the panel, against the compositor of `pace_tests.zig`.

const std = @import("std");
const c = @import("c");
const types = @import("types");
const overlay = @import("overlay.zig");
const pace = @import("pace_tests.zig");
const Proxy = pace.Proxy;
const Desk = pace.Desk;

const testing = std.testing;

/// Its card is 100 by 200, with room for a shadow.
const size: types.Size = .{ .width = 156, .height = 256 };
const card: overlay.Rect = .{ .x = 28, .y = 20, .width = 100, .height = 200 };

fn proxyOf(comptime T: type, proxy: Proxy) *T {
    return @ptrFromInt(@backingInt(proxy));
}

const Menu = struct {
    desk: Desk,

    fn init(self: *Menu) !void {
        try self.desk.init();
        const panel = self.desk.panel;
        panel.seat = proxyOf(c.struct_wl_seat, .seat);
        panel.globals.shell = proxyOf(c.struct_xdg_wm_base, .other);
        panel.has_keyboard = true;
    }

    fn deinit(self: *Menu) void {
        self.desk.panel.seat = null;
        self.desk.deinit();
    }

    /// The press among the events.
    fn press(self: *Menu) @FieldType(overlay.Event, "button") {
        while (self.desk.panel.nextEvent()) |event| if (event == .button and event.button.pressed) return event.button;
        unreachable;
    }

    /// The right button goes down at 900, 800 on the output, and the menu opens `x`, `y` from there.
    fn open(self: *Menu, x: i32, y: i32) !void {
        try self.openFrom(null, x, y);
    }

    fn openFrom(self: *Menu, from: ?overlay.PopupFrom, x: i32, y: i32) !void {
        const panel = self.desk.panel;
        self.desk.move(900.5, 800);
        self.desk.button(overlay.right_button, true, 77);
        const pressed = self.press();
        try panel.openPopup(size, card, from orelse .{ .at = pressed.at }, pressed.serial);
        try testing.expect(!panel.popup.?.hasRoom());
        pace.listenerOf(c.struct_zwlr_layer_surface_v1_listener, .ground_layer).configure.?(panel, proxyOf(c.struct_zwlr_layer_surface_v1, .ground_layer), 1, 1, 1);
        try testing.expect(!panel.popup.?.hasRoom());
        pace.listenerOf(c.struct_xdg_popup_listener, .xdg_popup).configure.?(panel, proxyOf(c.struct_xdg_popup, .xdg_popup), x, y, 100, 200);
        self.acknowledge();
        while (panel.nextEvent()) |_| {}
    }

    fn acknowledge(self: *Menu) void {
        pace.listenerOf(c.struct_xdg_surface_listener, .xdg_surface).configure.?(self.desk.panel, proxyOf(c.struct_xdg_surface, .xdg_surface), 2);
    }

    /// The pointer leaves the panel for the menu, at a place on its surface.
    fn enter(self: *Menu, x: f64, y: f64) void {
        const listener = pace.listenerOf(c.struct_wl_pointer_listener, .pointer);
        const mouse = proxyOf(c.wl_pointer, .pointer);
        listener.leave.?(self.desk.panel, mouse, 0, proxyOf(c.struct_wl_surface, .surface));
        listener.enter.?(self.desk.panel, mouse, 0, proxyOf(c.struct_wl_surface, .top), c.wl_fixed_from_double(x), c.wl_fixed_from_double(y));
    }

    /// The next event that is about the menu.
    fn next(self: *Menu) ?overlay.PopupEvent {
        while (self.desk.panel.nextEvent()) |event| if (event == .popup) return event.popup;
        return null;
    }

    fn present(self: *Menu) !void {
        try self.desk.panel.popup.?.present(self.desk.panel, {}, paint);
    }

    fn paint(_: void, _: types.Canvas) void {}
};

fn count(on: Proxy, what: @FieldType(pace.Asked, "what")) usize {
    var found: usize = 0;
    for (pace.menu_log.items) |asked| found += @intFromBool(asked.on == on and asked.what == what);
    return found;
}

test "a menu opens to the right of a press and below, and beside the bar away from the lyrics" {
    const Case = struct { from: ?overlay.PopupFrom, anchor: c_uint, gravity: c_uint, height: c_int, flips_across: bool };
    const at: overlay.Point = .{ .x = 200, .y = 20 };
    for ([_]Case{
        .{ .from = null, .anchor = c.XDG_POSITIONER_ANCHOR_TOP_LEFT, .gravity = c.XDG_POSITIONER_GRAVITY_BOTTOM_RIGHT, .height = 1, .flips_across = true },
        .{ .from = .{ .at = at, .beside = .{ .height = 54, .up = true } }, .anchor = c.XDG_POSITIONER_ANCHOR_TOP_LEFT, .gravity = c.XDG_POSITIONER_GRAVITY_TOP_RIGHT, .height = 54, .flips_across = false },
        .{ .from = .{ .at = at, .beside = .{ .height = 54, .up = false } }, .anchor = c.XDG_POSITIONER_ANCHOR_BOTTOM_LEFT, .gravity = c.XDG_POSITIONER_GRAVITY_BOTTOM_RIGHT, .height = 54, .flips_across = false },
    }) |case| {
        var menu: Menu = undefined;
        try menu.init();
        defer menu.deinit();
        try menu.openFrom(case.from, 0, 0);
        const asked = pace.positioner;
        try testing.expectEqual(case.anchor, asked.anchor);
        try testing.expectEqual(case.gravity, asked.gravity);
        try testing.expectEqual([4]c_int{ 0, 0, 1, case.height }, asked.rect);
        try testing.expectEqual(case.flips_across, asked.adjustment & c.XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_X != 0);
        const kept: c_uint = c.XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_Y | c.XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_X | c.XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_Y;
        try testing.expectEqual(kept, asked.adjustment & kept);
        if (case.from != null) try testing.expectEqual([2]c_int{ pace.place[0] + 200, pace.place[1] + 20 }, pace.ground);
    }
}

test "a release tells the serial of the press, on which a menu can open" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    menu.desk.move(900, 800);
    menu.desk.button(overlay.left_button, true, 77);
    menu.desk.button(overlay.left_button, false, 78);
    _ = menu.press();
    try testing.expectEqual(77, menu.desk.panel.nextEvent().?.button.serial);
}

test "the menu has a parent that stays where the click was, and the grab of that click" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try menu.open(0, 0);
    try testing.expectEqual([2]c_int{ 900, 800 }, pace.ground);
    // The grab comes before the popup is on the screen, and that after its parent is.
    const expected = [_]pace.Asked{
        .{ .on = .ground, .what = .made },
        .{ .on = .ground_layer, .what = .made },
        .{ .on = .keyboard, .what = .made },
        .{ .on = .ground, .what = .committed },
        .{ .on = .ground, .what = .committed },
        .{ .on = .top, .what = .made },
        .{ .on = .xdg_surface, .what = .made },
        .{ .on = .xdg_popup, .what = .made },
        .{ .on = .top_fractional, .what = .made },
        .{ .on = .ground_layer, .what = .parented },
        .{ .on = .xdg_popup, .what = .grabbed, .serial = 77 },
        .{ .on = .top, .what = .committed },
    };
    try testing.expectEqualDeep(&expected, pace.menu_log.items);
    // The panel goes on, and moves with its lines.
    var wider = pace.layout;
    wider.surface.x -= 50;
    wider.surface.width += 100;
    try menu.desk.panel.present(wider, &menu.desk, Desk.paint);
    try testing.expectEqual(expected.len, pace.menu_log.items.len);

    // What it is made of goes with it, the popup before its parent, the keyboard too.
    pace.menu_log.clearRetainingCapacity();
    menu.desk.panel.closePopup();
    try testing.expectEqualDeep(&[_]pace.Asked{
        .{ .on = .keyboard, .what = .destroyed },
        .{ .on = .top_fractional, .what = .destroyed },
        .{ .on = .xdg_popup, .what = .destroyed },
        .{ .on = .xdg_surface, .what = .destroyed },
        .{ .on = .top, .what = .destroyed },
        .{ .on = .ground_layer, .what = .destroyed },
        .{ .on = .ground, .what = .destroyed },
    }, pace.menu_log.items);
    try testing.expectEqual(null, menu.next());
}

test "the panel has no keyboard without a menu, and a menu none where there is none" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try testing.expectEqual(0, count(.keyboard, .made));
    menu.desk.panel.has_keyboard = false;
    try menu.open(0, 0);
    try testing.expectEqual(0, count(.keyboard, .made));
}

test "places on the menu are told from its card" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try menu.open(0, 0);
    menu.enter(38, 50);
    try testing.expectEqual(overlay.PopupEvent{ .pointer = .{ .x = 10, .y = 30 } }, menu.next().?);
    // On the menu it is not on the panel, whose wheel and buttons rest.
    try testing.expect(!menu.desk.panel.pointer.inside);
    menu.desk.button(overlay.left_button, true, 78);
    try testing.expectEqual(overlay.PopupEvent{ .button = .{ .code = overlay.left_button, .pressed = true } }, menu.next().?);
    try testing.expectEqual(78, menu.desk.panel.pointer.serial);
}

test "off the menu nothing is lit, and a press is the panel's to close it with" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try menu.open(0, 0);
    menu.enter(38, 50);
    _ = menu.next();
    pace.listenerOf(c.struct_wl_pointer_listener, .pointer).leave.?(menu.desk.panel, proxyOf(c.wl_pointer, .pointer), 0, proxyOf(c.struct_wl_surface, .top));
    try testing.expectEqual(.left, menu.next().?);
    menu.desk.move(900, 800);
    menu.desk.button(overlay.left_button, true, 79);
    try testing.expectEqual(.closed, menu.next().?);
}

test "with the button that opened it still down, the panel's pointer is the menu's" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    // No room below: it stands 200 above the click.
    try menu.open(1, -200);
    menu.desk.move(931, 650);
    try testing.expectEqual(overlay.PopupEvent{ .pointer = .{ .x = 30, .y = 50 } }, menu.next().?);
    // The panel moves on under the pointer, and the menu does not.
    var narrower = pace.layout;
    narrower.surface.x += 60;
    narrower.surface.width -= 120;
    try menu.desk.panel.present(narrower, &menu.desk, Desk.paint);
    menu.desk.move(932, 650);
    try testing.expectEqual(overlay.PopupEvent{ .pointer = .{ .x = 31, .y = 50 } }, menu.next().?);
    menu.desk.button(overlay.right_button, false, 79);
    try testing.expectEqual(overlay.PopupEvent{ .button = .{ .code = overlay.right_button, .pressed = false } }, menu.next().?);
    // Up, it says no more there.
    menu.desk.move(940, 650);
    try testing.expectEqual(null, menu.next());
    try testing.expect(menu.desk.panel.popup != null);
}

test "what the mouse did before the menu was placed is told when it is" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    const panel = menu.desk.panel;
    menu.desk.move(900.5, 800);
    menu.desk.button(overlay.right_button, true, 77);
    const press = menu.press();
    try panel.openPopup(size, card, .{ .at = press.at }, press.serial);
    menu.desk.move(931, 850);
    pace.listenerOf(c.struct_zwlr_layer_surface_v1_listener, .ground_layer).configure.?(panel, proxyOf(c.struct_zwlr_layer_surface_v1, .ground_layer), 1, 1, 1);
    pace.listenerOf(c.struct_xdg_popup_listener, .xdg_popup).configure.?(panel, proxyOf(c.struct_xdg_popup, .xdg_popup), 1, 2, 100, 200);
    try testing.expectEqual(overlay.PopupEvent{ .placed = .{ .x = -0.5, .y = -2 } }, menu.next().?);
    try testing.expectEqual(overlay.PopupEvent{ .pointer = .{ .x = 30, .y = 48 } }, menu.next().?);
}

test "a click that is over before the menu is made opens it where the button went down, by that press" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    menu.desk.move(900.5, 800);
    menu.desk.button(overlay.right_button, true, 77);
    menu.desk.move(940, 830);
    menu.desk.button(overlay.right_button, false, 78);
    const press = menu.press();
    pace.menu_log.clearRetainingCapacity();
    try menu.desk.panel.openPopup(size, card, .{ .at = press.at }, press.serial);
    pace.listenerOf(c.struct_zwlr_layer_surface_v1_listener, .ground_layer).configure.?(menu.desk.panel, proxyOf(c.struct_zwlr_layer_surface_v1, .ground_layer), 1, 1, 1);
    try testing.expectEqual([2]c_int{ 900, 800 }, pace.ground);
    for (pace.menu_log.items) |asked| if (asked.what == .grabbed) return testing.expectEqual(77, asked.serial);
    return error.NotGrabbed;
}

test "what was done on a popup is not told of the one opened in its place" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try menu.open(0, 0);
    while (menu.next()) |_| {}
    const panel = menu.desk.panel;
    panel.emit(.{ .popup = .{ .key = .escape } });
    panel.emit(.{ .scrolled = 1 });
    panel.emit(.{ .popup = .closed });
    try panel.openPopup(size, card, .{ .at = .{ .x = 0, .y = 0 } }, 1);
    try testing.expectEqual(overlay.Event{ .scrolled = 1 }, panel.nextEvent().?);
    try testing.expectEqual(null, panel.nextEvent());
}

test "what the wheel did over the menu does not count afterwards" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try menu.open(0, 0);
    const listener = pace.listenerOf(c.struct_wl_pointer_listener, .pointer);
    const mouse = proxyOf(c.wl_pointer, .pointer);
    menu.enter(38, 50);
    listener.axis_value120.?(menu.desk.panel, mouse, c.WL_POINTER_AXIS_VERTICAL_SCROLL, -90);
    listener.frame.?(menu.desk.panel, mouse);
    menu.desk.panel.closePopup();
    listener.enter.?(menu.desk.panel, mouse, 0, proxyOf(c.struct_wl_surface, .surface), 0, 0);
    while (menu.desk.panel.nextEvent()) |_| {}
    listener.axis_value120.?(menu.desk.panel, mouse, c.WL_POINTER_AXIS_VERTICAL_SCROLL, -30);
    listener.frame.?(menu.desk.panel, mouse);
    try testing.expectEqual(null, menu.desk.panel.nextEvent());
}

test "a press on the panel closes the menu and does nothing else, whichever button" {
    for ([_]u32{ overlay.left_button, overlay.right_button }) |code| {
        var menu: Menu = undefined;
        try menu.init();
        defer menu.deinit();
        try menu.open(0, 0);
        menu.desk.button(overlay.right_button, false, 78);
        _ = menu.next();
        menu.desk.button(code, true, 79);
        try testing.expectEqual(overlay.Event{ .popup = .closed }, menu.desk.panel.nextEvent().?);
        try testing.expectEqual(null, menu.desk.panel.nextEvent());
        try testing.expectEqual(null, menu.desk.panel.popup);
        // The next one is the panel's again.
        menu.desk.button(code, false, 80);
        menu.desk.button(code, true, 81);
        _ = menu.desk.panel.nextEvent();
        try testing.expectEqual(true, menu.desk.panel.nextEvent().?.button.pressed);
    }
}

test "the compositor's dismissal, the end of the parent, hiding, and another surface or output close it" {
    const Way = enum { dismissed, ground_closed, hidden, closed, replaced, output_gone };
    for (std.enums.values(Way)) |way| {
        var menu: Menu = undefined;
        try menu.init();
        defer menu.deinit();
        try menu.open(0, 0);
        const panel = menu.desk.panel;
        switch (way) {
            .dismissed => pace.listenerOf(c.struct_xdg_popup_listener, .xdg_popup).popup_done.?(panel, null),
            .ground_closed => pace.listenerOf(c.struct_zwlr_layer_surface_v1_listener, .ground_layer).closed.?(panel, null),
            .hidden => panel.hide(),
            .closed => panel.surfaceClosed(),
            .replaced => {
                menu.desk.tell(240);
                try testing.expect(panel.popup != null);
                panel.unsettled = true;
                _ = try panel.prepare();
            },
            // What the registry does when the output of the panel goes.
            .output_gone => panel.retire(),
        }
        try testing.expectEqual(null, panel.popup);
        try testing.expectEqual(.closed, menu.next().?);
        try testing.expectEqual(1, count(.xdg_popup, .destroyed));
        try testing.expectEqual(1, count(.ground, .destroyed));
    }
}

test "a dismissal is acted on before the press that follows it" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try menu.open(0, 0);
    pace.listenerOf(c.struct_xdg_popup_listener, .xdg_popup).popup_done.?(menu.desk.panel, null);
    menu.desk.button(overlay.right_button, true, 80);
    try testing.expectEqual(overlay.Event{ .popup = .closed }, menu.desk.panel.nextEvent().?);
    try testing.expectEqual(overlay.right_button, menu.desk.panel.nextEvent().?.button.code);
}

test "keys are told as what they are, once, and count as the last click" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try menu.open(0, 0);
    const listener = pace.listenerOf(c.struct_wl_keyboard_listener, .keyboard);
    for ([_]struct { u32, ?overlay.Key }{ .{ 1, .escape }, .{ 28, .enter }, .{ 96, .enter }, .{ 102, .home }, .{ 103, .up }, .{ 107, .end }, .{ 108, .down }, .{ 30, null } }, 90..) |case, serial| {
        listener.key.?(menu.desk.panel, null, @intCast(serial), 0, case[0], c.WL_KEYBOARD_KEY_STATE_PRESSED);
        listener.key.?(menu.desk.panel, null, 200, 0, case[0], c.WL_KEYBOARD_KEY_STATE_RELEASED);
        const key = case[1] orelse {
            try testing.expectEqual(null, menu.next());
            continue;
        };
        try testing.expectEqual(overlay.PopupEvent{ .key = key }, menu.next().?);
        try testing.expectEqual(null, menu.next());
        try testing.expectEqual(@as(u32, @intCast(serial)), menu.desk.panel.pointer.serial);
    }
}

test "the menu takes the panel's scale at first, then its own, and a buffer for it" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try menu.open(0, 0);
    const popup = &menu.desk.panel.popup.?;
    try testing.expectEqual(menu.desk.panel.surface.?.scale, popup.scale);
    try menu.present();
    try testing.expectEqual(size, popup.buffers.slots[0].?.size);
    pace.listenerOf(c.struct_wp_fractional_scale_v1_listener, .top_fractional).preferred_scale.?(menu.desk.panel, null, 150);
    try testing.expectEqual(150, popup.scale);
    try menu.present();
    try testing.expectEqual(types.Size{ .width = 195, .height = 320 }, popup.buffers.slots[1].?.size);
    // Where the compositor moves it, the configure takes effect without another picture.
    const before = count(.top, .committed);
    menu.acknowledge();
    try testing.expectEqual(before + 1, count(.top, .committed));
}

test "with every buffer held the menu waits for one" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try menu.open(0, 0);
    const popup = &menu.desk.panel.popup.?;
    while (popup.buffers.available()) try menu.present();
    try testing.expect(!popup.hasRoom());
    popup.buffers.slots[1].?.busy = false;
    try testing.expect(popup.hasRoom());
}

test "the wheel over the popup is told to it, in whole steps" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    try menu.open(0, 0);
    const listener = pace.listenerOf(c.struct_wl_pointer_listener, .pointer);
    const mouse = proxyOf(c.wl_pointer, .pointer);
    menu.enter(38, 50);
    _ = menu.next();
    for (0..4) |_| {
        listener.axis_value120.?(menu.desk.panel, mouse, c.WL_POINTER_AXIS_VERTICAL_SCROLL, 30);
        listener.frame.?(menu.desk.panel, mouse);
    }
    try testing.expectEqual(overlay.PopupEvent{ .wheel = -1 }, menu.next().?);
    try testing.expectEqual(null, menu.next());
}

test "the wheel over the panel does nothing while the menu is open" {
    var menu: Menu = undefined;
    try menu.init();
    defer menu.deinit();
    const listener = pace.listenerOf(c.struct_wl_pointer_listener, .pointer);
    const mouse = proxyOf(c.wl_pointer, .pointer);
    for ([_]bool{ false, true }) |opened| {
        if (opened) try menu.open(0, 0) else menu.desk.move(900, 800);
        while (menu.desk.panel.nextEvent()) |_| {}
        listener.axis_value120.?(menu.desk.panel, mouse, c.WL_POINTER_AXIS_VERTICAL_SCROLL, -120);
        listener.frame.?(menu.desk.panel, mouse);
        try testing.expectEqual(!opened, menu.desk.panel.nextEvent() != null);
    }
}
