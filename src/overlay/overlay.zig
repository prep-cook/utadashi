//! The layer-shell surface: input, scale and outputs.

const std = @import("std");
const types = @import("types");
const c = @import("c");
const activation = @import("activation.zig");
const blur = @import("blur.zig");
const drag = @import("drag.zig");
const geometry = @import("geometry.zig");
const label_file = @import("label.zig");
const outputs = @import("outputs.zig");
const pointer = @import("pointer.zig");
const popup_file = @import("popup.zig");
const registry = @import("registry.zig");
const Buffers = @import("buffers.zig").Buffers;
const Output = outputs.Output;
const Surface = @import("surface.zig").Surface;

pub const Cursor = @import("cursor.zig").Cursor;
pub const Rounded = blur.Rounded;
pub const Shape = blur.Shape;
pub const Input = geometry.Input;
pub const Layout = geometry.Layout;
pub const Place = geometry.Place;
pub const Point = geometry.Point;
pub const Rect = geometry.Rect;
pub const seenAt = geometry.seenAt;
pub const stand = geometry.stand;
pub const left_button = pointer.left_button;
pub const right_button = pointer.right_button;
pub const Key = popup_file.Key;
pub const LabelSpot = label_file.Spot;
pub const Popup = popup_file.Popup;
pub const PopupEvent = popup_file.Event;
pub const PopupFrom = popup_file.From;

pub const Event = union(enum) {
    /// There is room for a picture: the last one has been shown, or the surface is new or changed.
    frame,
    /// The person moved the panel; `Overlay.placement` has the new place.
    dragged,
    button: struct {
        at: Point,
        /// From linux/input-event-codes.h.
        code: u32,
        pressed: bool,
        /// Of the last press, for a release too: only a press can open a popup.
        serial: u32,
    },
    entered: Point,
    /// The pointer moved on the panel without dragging it, or the panel moved under it.
    moved: Point,
    left,
    /// The wheel was turned on the panel: steps, up positive.
    scrolled: i32,
    /// The next canvas has another scale.
    scale_changed,
    /// The panel is on another monitor.
    output_changed,
    /// `Overlay.canBlur` has another answer. A `frame` follows.
    blur_changed,
    /// The answer to `askToken`, borrowed until the next one. Empty when unusable.
    token: []const u8,
    popup: PopupEvent,
};

pub const OpenError = error{ NoDisplay, NoShm, NoCompositor, NoLayerShell, ConnectionLost, OutOfMemory };
pub const Error = error{ConnectionLost} || std.mem.Allocator.Error;

/// The monitors by name, and which is in use.
/// `width` is the logical width of the output the panel is on, or would be shown on; null
/// until the compositor has told it.
pub const Outputs = struct { names: []const []const u8, current: ?usize, width: ?u32 };

pub const Overlay = struct {
    gpa: std.mem.Allocator,
    display: *c.struct_wl_display,
    registry: *c.wl_registry,
    globals: registry.Globals = .{},
    seat: ?*c.struct_wl_seat = null,
    has_keyboard: bool = false,
    outputs: std.ArrayList(*Output) = .empty,
    /// Where the person put the panel, kept up to date. `output` is the preferred monitor,
    /// which may be disconnected. `locked` is the caller's alone.
    placement: types.Placement,
    surface: ?Surface = null,
    buffers: Buffers = .{},
    /// The menu over the panel. Its listeners need it to stay where it is.
    popup: ?Popup = null,
    /// Made for the first label on this surface.
    label: ?label_file.Label = null,
    pointer: pointer.Pointer = .{},
    blur: blur.Blur = .{},
    activation: activation.Activation = .{},
    events: std.ArrayList(Event) = .empty,
    frame_due: bool = false,
    /// The compositor held every buffer when the caller wanted to draw.
    starved: bool = false,
    /// Outputs changed, so the panel may belong elsewhere or need another surface.
    unsettled: bool = false,
    /// Runs after `closed` until the cause of it, if any, has been announced.
    closed_sync: ?*c.wl_callback = null,
    /// The monitor last reported by `output_changed`.
    shown_on: ?*Output = null,
    /// An error inside a listener, returned by the next `prepare` or `finish`.
    failure: ?Error = null,

    /// Connects to the compositor. The surface appears during the poll loop, and
    /// the first `frame` event asks for its content.
    pub fn open(gpa: std.mem.Allocator, placement: types.Placement) OpenError!*Overlay {
        const self = try gpa.create(Overlay);
        errdefer gpa.destroy(self);
        const preferred = try gpa.dupe(u8, placement.output);
        errdefer gpa.free(preferred);
        const display = c.wl_display_connect(null) orelse return error.NoDisplay;
        errdefer c.wl_display_disconnect(display);
        const proxy = c.wl_display_get_registry(display) orelse return error.OutOfMemory;
        self.* = .{ .gpa = gpa, .display = display, .registry = proxy, .placement = placement };
        self.placement.output = preferred;
        errdefer self.release();
        _ = c.wl_registry_add_listener(proxy, &registry.listener, self);
        if (c.wl_display_roundtrip(display) < 0) return error.ConnectionLost;
        if (self.failure) |failure| return failure;
        if (self.globals.compositor == null) return error.NoCompositor;
        if (self.globals.shm == null) return error.NoShm;
        if (self.globals.layer_shell == null) return error.NoLayerShell;
        return self;
    }

    pub fn close(self: *Overlay) void {
        self.release();
        c.wl_display_disconnect(self.display);
        self.gpa.free(self.placement.output);
        self.gpa.destroy(self);
    }

    fn release(self: *Overlay) void {
        self.retire();
        self.pointer.deinit();
        self.activation.deinit(self.gpa);
        if (self.closed_sync) |sync| c.wl_callback_destroy(sync);
        if (self.seat) |seat| c.wl_seat_destroy(seat);
        self.blur.deinit(self.gpa);
        for (self.outputs.items) |output| registry.destroyOutput(self, output);
        self.outputs.deinit(self.gpa);
        self.events.deinit(self.gpa);
        inline for (comptime std.meta.fieldNames(registry.Globals)) |name| {
            if (@field(self.globals, name)) |proxy| c.wl_proxy_destroy(@ptrCast(proxy));
        }
        c.wl_registry_destroy(self.registry);
    }

    pub fn fd(self: *Overlay) std.posix.fd_t {
        return c.wl_display_get_fd(self.display);
    }

    /// Call before polling `fd`. Returns the poll events to wait for, and then
    /// `finish` must follow. Null means `nextEvent` has something to handle first;
    /// call again after that.
    pub fn prepare(self: *Overlay) Error!?i16 {
        while (true) {
            try self.dispatch();
            if (self.events.items.len > 0 or self.frame_due) return null;
            try self.catchUp();
            if (self.events.items.len > 0) return null;
            if (c.wl_display_prepare_read(self.display) == 0) break;
        }
        if (c.wl_display_flush(self.display) >= 0) return std.posix.POLL.IN;
        // The socket is full; the rest goes out once it is writable.
        if (std.posix.errno(-1) == .AGAIN) return std.posix.POLL.IN | std.posix.POLL.OUT;
        c.wl_display_cancel_read(self.display);
        return error.ConnectionLost;
    }

    /// Ends what `prepare` began, with the poll result for `fd`; 0 when the poll timed out or failed.
    pub fn finish(self: *Overlay, revents: i16) Error!void {
        if (revents & ~@as(i16, std.posix.POLL.OUT) == 0) {
            c.wl_display_cancel_read(self.display);
        } else if (c.wl_display_read_events(self.display) < 0) return error.ConnectionLost;
        try self.dispatch();
    }

    fn dispatch(self: *Overlay) Error!void {
        if (c.wl_display_dispatch_pending(self.display) < 0) return error.ConnectionLost;
        // Only now, because one change of monitors arrives as several events.
        if (self.unsettled) try self.settle();
        if (self.starved and self.buffers.available()) {
            self.starved = false;
            self.frame_due = true;
        }
        if (self.failure) |failure| return failure;
    }

    pub fn nextEvent(self: *Overlay) ?Event {
        if (self.events.items.len > 0) return self.events.orderedRemove(0);
        defer self.frame_due = false;
        return if (self.frame_due) .frame else null;
    }

    /// Commits a panel as `layout` says, which is made for the place `where` returns, drawn
    /// by `draw`. The input region changes with the picture. Call it only when `hasRoom`. A
    /// `frame` event follows when the next picture can come.
    pub fn present(
        self: *Overlay,
        layout: Layout,
        context: anytype,
        comptime draw: fn (@TypeOf(context), types.Canvas) void,
    ) !void {
        const surface = &self.surface.?;
        const buffer = try self.buffers.take(self.globals.shm.?, geometry.bufferSize(layout.surface.size(), surface.scale));
        draw(context, buffer.canvas(surface.scale));

        const old = surface.rect;
        const moved = !std.meta.eql(old, layout.surface);
        if (layout.place) |center| self.setPlace(center);
        surface.anchor = self.anchor(surface.area.?);
        surface.card = layout.card;
        if (moved) surface.setRect(layout.surface);
        if (moved or !std.meta.eql(surface.input, layout.input)) try surface.setInput(self.globals.compositor, layout.input);
        surface.attach(buffer.proxy);
        buffer.busy = true;
        try self.blur.apply(self.globals.compositor, surface.proxy);
        try self.commit(old);
    }

    /// Commits what the surface was told, which was at `before`.
    fn commit(self: *Overlay, before: ?Rect) Error!void {
        const surface = &self.surface.?;
        try surface.commit(self);
        const rect = surface.rect.?;
        if (std.meta.eql(before, rect)) return;
        try self.pointer.trackMove(self, rect);
        if (self.pointer.surfaceMoved(before orelse return, rect)) self.emit(.{ .moved = self.pointer.at });
    }

    /// Commits what no picture has taken along: the place the panel has been moved to, and
    /// the answer to a configure. Once a refresh, like a picture.
    fn catchUp(self: *Overlay) Error!void {
        const surface = if (self.surface) |*surface| surface else return;
        if (surface.frame != null) return;
        const before = surface.rect orelse return;
        const here = self.where().?;
        // The picture has placed a card that is changing its width; only another place moves it.
        const rect = if (std.meta.eql(here.anchor, surface.anchor)) before else geometry.place(here, before.size(), surface.card);
        surface.anchor = here.anchor;
        const moved = !std.meta.eql(before, rect);
        if (moved) surface.setRect(rect);
        if (moved or surface.acknowledged) try self.commit(before);
    }

    /// Whether a picture can be presented: the output is known, the last commit has been
    /// shown and a buffer is free. If not, a `frame` event follows when it can.
    pub fn hasRoom(self: *Overlay) bool {
        const surface = self.surface orelse return false;
        if (surface.area == null or surface.frame != null) return false;
        self.starved = !self.buffers.available();
        return !self.starved;
    }

    /// Where a card belongs now, during a drag too. Null until the output is known.
    pub fn where(self: *const Overlay) ?Place {
        const area = self.outputSize() orelse return null;
        return .{ .anchor = self.anchor(area), .area = area };
    }

    /// Where the surface is, which pointer positions are relative to. Null before it
    /// has been anywhere.
    pub fn surfaceRect(self: *const Overlay) ?Rect {
        const surface = self.surface orelse return null;
        return surface.rect;
    }

    /// Whether the panel is following the mouse.
    pub fn dragging(self: *const Overlay) bool {
        return self.pointer.drag != null;
    }

    fn setPlace(self: *Overlay, center: Point) void {
        const area = self.surface.?.area.?;
        self.placement.x = @floatCast(center.x / @as(f64, @floatFromInt(area.width)));
        self.placement.y = @floatCast(center.y / @as(f64, @floatFromInt(area.height)));
    }

    /// Blurs what is behind `shape` from the next `present` on, so that the blur and
    /// the picture change together. Null takes the blur away. The shape is kept
    /// while the compositor cannot blur, and for the next surface.
    pub fn setBlur(self: *Overlay, shape: ?Shape) Error!void {
        try self.blur.set(self.gpa, shape);
    }

    /// Shows a label, drawn by `draw` when it is another picture, or none, from the next
    /// `present` on, which must follow. Call it only when `hasRoom`. False when the label
    /// found no free buffer: none shows then, and a later call brings it.
    pub fn setLabel(self: *Overlay, spot: ?LabelSpot, context: anytype, comptime draw: fn (@TypeOf(context), types.Canvas) void) !bool {
        const wanted = spot orelse {
            if (self.label) |*label| label.hide();
            return true;
        };
        const surface = &self.surface.?;
        if (self.label == null) self.label = try .create(self, surface);
        return if (self.label) |*label| label.show(self, wanted, surface.scale, context, draw) else true;
    }

    /// Without it the background has to be more opaque.
    pub fn canBlur(self: *const Overlay) bool {
        return self.blur.available();
    }

    pub fn hide(self: *Overlay) void {
        self.placement.hidden = true;
        self.retire();
    }

    /// A `frame` event follows.
    pub fn show(self: *Overlay) void {
        self.placement.hidden = false;
        self.unsettled = true;
    }

    /// Moves the panel to the same place on the next monitor and prefers that one
    /// from now on; a hidden panel shows there. Does nothing when there is no other.
    pub fn moveToNextOutput(self: *Overlay) Error!void {
        const start = (if (self.surface) |surface| surface.output else null) orelse outputs.expected(self.outputs.items, self.placement.output, self.shown_on) orelse return;
        const output = outputs.next(self.outputs.items, start) orelse return;
        try self.prefer(output);
        self.unsettled = true;
    }

    /// Whether there is another monitor to move the panel to.
    pub fn hasOtherOutput(self: *const Overlay) bool {
        return outputs.several(self.outputs.items);
    }

    /// Moves the panel to the same place on the monitor called `name` and prefers
    /// that one from now on. False, changing nothing, when there is no such monitor.
    pub fn moveToOutput(self: *Overlay, name: []const u8) Error!bool {
        for (self.outputs.items) |output| {
            if (!output.ready or !std.mem.eql(u8, output.name, name)) continue;
            try self.prefer(output);
            self.unsettled = true;
            return true;
        }
        return false;
    }

    /// Prefers no monitor from now on. The panel stays where it is, and the compositor
    /// chooses the next time it has no place yet.
    pub fn preferNoOutput(self: *Overlay) void {
        self.gpa.free(self.placement.output);
        self.placement.output = "";
    }

    /// Asks for what lets another program's window take the focus because of the last
    /// click on the panel. A `token` event follows. False where there is none to be had.
    pub fn askToken(self: *Overlay) Error!bool {
        const manager = self.globals.activation orelse return false;
        const surface = self.surface orelse return false;
        try self.activation.ask(self, manager, self.seat orelse return false, surface.proxy, self.pointer.serial);
        return true;
    }

    /// Opens a popup of `size` where `start` says, on the strength of the `serial` of a press
    /// that was told, or as near as it is whole. `card` is what is seen of it, without its shadow.
    /// Does nothing where the compositor has none.
    pub fn openPopup(self: *Overlay, size: types.Size, card: Rect, start: PopupFrom, serial: u32) Error!void {
        self.closePopup();
        // What was done on the one before is not for this one.
        var index: usize = self.events.items.len;
        while (index > 0) {
            index -= 1;
            if (self.events.items[index] == .popup) _ = self.events.orderedRemove(index);
        }
        self.popup = try Popup.create(self, size, card, start, serial) orelse return;
    }

    /// Of the last press of a button or a key, on the strength of which a popup is opened
    /// by what was not told one.
    pub fn pressSerial(self: *const Overlay) u32 {
        return self.pointer.press_serial;
    }

    /// Does nothing without one. No `closed` event follows.
    pub fn closePopup(self: *Overlay) void {
        if (self.popup) |*popup| popup.destroy();
        self.popup = null;
        // What it was short of a step is not the panel's.
        self.pointer.scroll = .{};
    }

    /// The popup is gone by another's doing.
    pub fn dismissPopup(self: *Overlay) void {
        if (self.popup == null) return;
        self.closePopup();
        self.emit(.{ .popup = .closed });
    }

    /// The monitors there are and the one the panel is on, or would be shown on. The
    /// names are borrowed until the next `prepare` or `finish`; `names` itself is the
    /// caller's.
    pub fn listOutputs(self: *const Overlay, gpa: std.mem.Allocator) !Outputs {
        const here = if (self.surface) |surface| surface.output else null;
        const used = here orelse outputs.expected(self.outputs.items, self.placement.output, self.shown_on);
        var names: std.ArrayList([]const u8) = .empty;
        errdefer names.deinit(gpa);
        var current: ?usize = null;
        for (self.outputs.items) |output| {
            if (!output.ready) continue;
            if (output == used) current = names.items.len;
            try names.append(gpa, output.name);
        }
        // What the panel is drawn for, where it has a surface that was told.
        const area = if (self.surface) |surface| surface.area else null;
        const width = if (area) |size| size.width else if (used) |output| output.width else null;
        return .{ .names = try names.toOwnedSlice(gpa), .current = current, .width = width };
    }

    /// Lets the panel follow the mouse until the left button is released. Call it
    /// when a press lands on something that drags. A click causes no `dragged` event.
    pub fn beginDrag(self: *Overlay) void {
        self.pointer.beginDrag();
    }

    /// What the pointer is on now. It goes back to `default` when the pointer leaves.
    pub fn setCursor(self: *Overlay, cursor: Cursor) void {
        self.pointer.cursor.wanted = cursor;
        self.pointer.cursor.update(self.pointer.drag != null);
    }

    /// Logical size of the monitor the panel is on, null until the compositor has told it.
    pub fn outputSize(self: *const Overlay) ?types.Size {
        const surface = self.surface orelse return null;
        return surface.area;
    }

    // The rest serves the other files of this module.

    pub fn from(data: ?*anyopaque) *Overlay {
        return @ptrCast(@alignCast(data));
    }

    pub fn emit(self: *Overlay, event: Event) void {
        self.events.append(self.gpa, event) catch |err| self.fail(err);
    }

    pub fn fail(self: *Overlay, failure: Error) void {
        self.failure = failure;
    }

    /// Puts the surface where the current outputs and wishes say it belongs.
    fn settle(self: *Overlay) Error!void {
        self.unsettled = false;
        if (self.placement.hidden) return;
        const current = if (self.surface) |surface| surface.output else null;
        const target = switch (outputs.choose(self.outputs.items, self.placement.output, current)) {
            .nothing => return self.retire(),
            .compositor => null,
            .output => |output| output,
        };
        if (self.surface) |surface| if (current == target and !surface.outdated and !surface.rescaled) return;
        const scale = if (self.surface) |surface| (if (current == target) surface.scale else 120) else 120;
        self.retire();
        self.surface = try .create(self, target, scale);
    }

    /// Ends the surface with everything that belongs to it. Does nothing without one.
    pub fn retire(self: *Overlay) void {
        self.dismissPopup();
        self.pointer.forget(self);
        self.starved = false;
        self.frame_due = false;
        self.blur.release();
        if (self.label) |*label| label.destroy();
        self.label = null;
        if (self.surface) |*surface| surface.destroy();
        self.surface = null;
        self.buffers.deinit();
    }

    pub fn surfaceClosed(self: *Overlay) void {
        self.retire();
        // The compositor may announce the removal of the output only after this.
        // Until then the output looks usable, and a new surface there would be closed too.
        if (self.closed_sync) |sync| c.wl_callback_destroy(sync);
        self.closed_sync = c.wl_display_sync(self.display) orelse return self.fail(error.OutOfMemory);
        _ = c.wl_callback_add_listener(self.closed_sync, &closed_sync_listener, self);
    }

    pub fn surfaceEntered(self: *Overlay, output: *Output) void {
        const surface = &self.surface.?;
        if (surface.output == null) {
            surface.output = output;
            if (surface.fractional == null) self.setScale(output.scale * 120);
        }
        if (surface.output != output or self.shown_on == output) return;
        self.shown_on = output;
        self.emit(.output_changed);
    }

    pub fn setScale(self: *Overlay, scale: u32) void {
        const surface = &self.surface.?;
        // Only the last scale told before `settle` counts: a compositor may tell a new
        // surface a provisional one first.
        if (surface.area == null) surface.measured_scale = scale;
        surface.rescaled = scale != surface.measured_scale;
        if (surface.rescaled) self.unsettled = true;
        if (surface.scale == scale) return;
        surface.scale = scale;
        self.emit(.scale_changed);
    }

    /// The output the panel is on has another logical size, or may have.
    pub fn outputChanged(self: *Overlay) void {
        const surface = &self.surface.?;
        // The size is still to come, and will be the new one.
        if (surface.area == null) return;
        surface.outdated = true;
        self.unsettled = true;
        // A release still to come must not save a place worked out for the old size.
        self.pointer.endDrag();
        self.pointer.press = null;
    }

    /// The default place, on the monitor the panel is on. A drag under way wins, as
    /// its release sets the place anew.
    pub fn resetPlace(self: *Overlay) void {
        const default: types.Placement = .{};
        self.placement.x = default.x;
        self.placement.y = default.y;
    }

    fn anchor(self: *const Overlay, area: types.Size) Point {
        return if (self.pointer.drag) |current| current.committed() else geometry.anchorAt(self.placement, area);
    }

    /// Keeps the place the drag has come to, which `catchUp` or a picture takes the panel to.
    pub fn finishDrag(self: *Overlay) void {
        const ended = self.pointer.drag orelse return;
        self.pointer.endDrag();
        const surface = self.surface.?;
        // The release, and hover after it, go by where the pointer is now.
        self.pointer.at = ended.pointerOn(surface.rect.?);
        if (!ended.moved()) return;
        self.setPlace(geometry.stand(.{ .anchor = ended.anchor, .area = surface.area.? }, surface.card.size()).center());
        if (surface.output) |output| self.prefer(output) catch |err| self.fail(err);
        self.emit(.dragged);
    }

    fn prefer(self: *Overlay, output: *const Output) Error!void {
        const name = try self.gpa.dupe(u8, output.name);
        self.gpa.free(self.placement.output);
        self.placement.output = name;
    }
};

const closed_sync_listener: c.struct_wl_callback_listener = .{ .done = onClosedSync };
fn onClosedSync(data: ?*anyopaque, callback: ?*c.wl_callback, _: u32) callconv(.c) void {
    const self: *Overlay = .from(data);
    c.wl_callback_destroy(callback);
    self.closed_sync = null;
    self.unsettled = true;
}

test {
    std.testing.refAllDecls(Overlay);
    _ = activation;
    _ = blur;
    _ = @import("buffers.zig");
    _ = @import("cursor.zig");
    _ = drag;
    _ = geometry;
    _ = @import("label_tests.zig");
    _ = outputs;
    _ = @import("pace_tests.zig");
    _ = @import("place_tests.zig");
    _ = pointer;
    _ = @import("popup_tests.zig");
    _ = registry;
}
