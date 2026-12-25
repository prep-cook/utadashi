//! Blur of what lies behind the panel, over `ext_background_effect_v1` or, for
//! compositors without it such as Plasma 6.6, `org_kde_kwin_blur`.

const std = @import("std");
const c = @import("c");
const Rect = @import("geometry.zig").Rect;
const Overlay = @import("overlay.zig").Overlay;
const Event = @import("overlay.zig").Event;

/// A rectangle with rounded corners, in logical pixels from the surface's top left.
pub const Rounded = struct { rect: Rect, radius: u32 = 0 };

pub const Shape = []const Rounded;

pub const Blur = struct {
    effects: ?*c.ext_background_effect_manager_v1 = null,
    /// The blur bit of the last `capabilities` event.
    effects_blur: bool = false,
    kde: ?*c.org_kde_kwin_blur_manager = null,
    /// The registry name of `kde`, which KWin withdraws when its blur effect is switched off.
    kde_global: u32 = 0,
    shape: std.ArrayList(Rounded) = .empty,
    /// What the current surface was given.
    object: ?Object = null,
    /// `shape` has not been sent.
    stale: bool = false,

    const Object = union(enum) {
        effect: *c.ext_background_effect_surface_v1,
        kde: *c.org_kde_kwin_blur,
    };

    pub fn deinit(self: *Blur, gpa: std.mem.Allocator) void {
        self.release();
        if (self.effects) |manager| c.ext_background_effect_manager_v1_destroy(manager);
        if (self.kde) |manager| c.org_kde_kwin_blur_manager_destroy(manager);
        self.shape.deinit(gpa);
    }

    pub fn available(self: *const Blur) bool {
        return if (self.effects != null) self.effects_blur else self.kde != null;
    }

    pub fn set(self: *Blur, gpa: std.mem.Allocator, shape: ?Shape) !void {
        const wanted = shape orelse &.{};
        if (same(self.shape.items, wanted)) return;
        try self.shape.ensureTotalCapacity(gpa, wanted.len);
        self.shape.clearRetainingCapacity();
        self.shape.appendSliceAssumeCapacity(wanted);
        self.stale = true;
    }

    /// Releases what the surface was given; call it before the surface goes away.
    /// The next `apply` makes it again.
    pub fn release(self: *Blur) void {
        self.replace(null);
        self.stale = self.shape.items.len > 0;
    }

    /// Sends a changed shape, which takes effect with the surface's next commit.
    /// `ext_background_effect_v1` double-buffers the region. The KDE protocol gets a
    /// new object for each change, as in KWindowSystem, for the surface commit to take.
    pub fn apply(self: *Blur, compositor: ?*c.struct_wl_compositor, surface: *c.wl_surface) !void {
        if (!self.takeChange()) return;
        if (self.shape.items.len == 0) {
            if (self.object) |object| {
                if (object == .kde) c.org_kde_kwin_blur_manager_unset(self.kde, surface);
            }
            return self.replace(null);
        }
        const region = c.wl_compositor_create_region(compositor) orelse return error.OutOfMemory;
        defer c.wl_region_destroy(region);
        for (self.shape.items) |rounded| cover(rounded, region, addToRegion);
        if (self.effects) |effects| {
            if (self.object == null) {
                const effect = c.ext_background_effect_manager_v1_get_background_effect(effects, surface) orelse return error.OutOfMemory;
                self.object = .{ .effect = effect };
            }
            c.ext_background_effect_surface_v1_set_blur_region(self.object.?.effect, region);
        } else {
            const blur = c.org_kde_kwin_blur_manager_create(self.kde, surface) orelse return error.OutOfMemory;
            c.org_kde_kwin_blur_set_region(blur, region);
            c.org_kde_kwin_blur_commit(blur);
            self.replace(.{ .kde = blur });
        }
    }

    /// Whether there is something to send, which then counts as sent.
    fn takeChange(self: *Blur) bool {
        defer self.stale = false;
        return self.stale and self.available();
    }

    fn replace(self: *Blur, object: ?Object) void {
        if (self.object) |old| switch (old) {
            .effect => |effect| c.ext_background_effect_surface_v1_destroy(effect),
            .kde => |blur| c.org_kde_kwin_blur_release(blur),
        };
        self.object = object;
    }
};

// The rest keeps `owner.blur` in step with the registry.

/// The `capabilities` event that follows says whether `manager` can blur.
pub fn bindEffects(owner: *Overlay, manager: *c.ext_background_effect_manager_v1) void {
    const before = owner.canBlur();
    owner.blur.effects = manager;
    _ = c.ext_background_effect_manager_v1_add_listener(manager, &effects_listener, owner);
    changed(owner, before);
}

pub fn bindKde(owner: *Overlay, manager: *c.org_kde_kwin_blur_manager, global: u32) void {
    const before = owner.canBlur();
    owner.blur.kde = manager;
    owner.blur.kde_global = global;
    changed(owner, before);
}

pub fn globalRemoved(owner: *Overlay, global: u32) void {
    const manager = owner.blur.kde orelse return;
    if (owner.blur.kde_global != global) return;
    const before = owner.canBlur();
    c.org_kde_kwin_blur_manager_destroy(manager);
    owner.blur.kde = null;
    changed(owner, before);
}

/// Tells the caller when `canBlur` has another answer than `before`.
fn changed(owner: *Overlay, before: bool) void {
    if (owner.canBlur() == before) return;
    // A compositor that lost the ability has dropped the effect; make it anew later.
    owner.blur.release();
    owner.frame_due = true;
    owner.emit(.blur_changed);
}

const effects_listener: c.struct_ext_background_effect_manager_v1_listener = .{ .capabilities = onCapabilities };

fn onCapabilities(data: ?*anyopaque, _: ?*c.ext_background_effect_manager_v1, flags: u32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    const before = owner.canBlur();
    owner.blur.effects_blur = flags & c.EXT_BACKGROUND_EFFECT_MANAGER_V1_CAPABILITY_BLUR != 0;
    changed(owner, before);
}

fn addToRegion(region: *c.wl_region, rect: Rect) void {
    c.wl_region_add(region, rect.x, rect.y, @intCast(rect.width), @intCast(rect.height));
}

fn same(a: Shape, b: Shape) bool {
    if (a.len != b.len) return false;
    for (a, b) |left, right| {
        if (!std.meta.eql(left, right)) return false;
    }
    return true;
}

/// Calls `add` with rectangles that together fill `shape`; a `wl_region` has no
/// other form. Only pixels wholly inside the rounded corners are taken, so the
/// blur never shows past the drawn edge.
fn cover(shape: Rounded, context: anytype, comptime add: fn (@TypeOf(context), Rect) void) void {
    const rect = shape.rect;
    // Twice the radius, because a pill of odd height has a radius of half pixels.
    const diameter: u32 = @min(shape.radius *| 2, rect.width, rect.height);
    const corner = (diameter + 1) / 2;
    if (rect.height > 2 * corner) {
        add(context, .{ .x = rect.x, .y = rect.y + @as(i32, @intCast(corner)), .width = rect.width, .height = rect.height - 2 * corner });
    }
    for (0..corner) |i| {
        const row: u32 = @intCast(i);
        const rise: u64 = diameter - 2 * row;
        const half_chord: u32 = std.math.sqrt(@as(u64, diameter) * diameter - rise * rise);
        const inset = (diameter - half_chord + 1) / 2;
        if (rect.width <= 2 * inset) continue;
        for ([_]u32{ row, rect.height - 1 - row }) |y| {
            add(context, .{ .x = rect.x + @as(i32, @intCast(inset)), .y = rect.y + @as(i32, @intCast(y)), .width = rect.width - 2 * inset, .height = 1 });
        }
    }
}

const Pixels = struct {
    const side = 80;
    set: [side][side]bool = @splat(@splat(false)),

    fn add(self: *Pixels, rect: Rect) void {
        for (@intCast(rect.y)..@as(usize, @intCast(rect.y)) + rect.height) |y| {
            for (@intCast(rect.x)..@as(usize, @intCast(rect.x)) + rect.width) |x| self.set[y][x] = true;
        }
    }
};

/// Whether the pixel at `x`, `y` lies wholly inside `shape`, by the distance of
/// its four corners from the rectangle that the arc centres span.
fn wholly(shape: Rounded, x: usize, y: usize) bool {
    const left: f64 = @floatFromInt(shape.rect.x);
    const top: f64 = @floatFromInt(shape.rect.y);
    const width: f64 = @floatFromInt(shape.rect.width);
    const height: f64 = @floatFromInt(shape.rect.height);
    const radius = @min(@as(f64, @floatFromInt(shape.radius)), width / 2, height / 2);
    for ([_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |corner| {
        const px = @as(f64, @floatFromInt(x + corner[0])) - left;
        const py = @as(f64, @floatFromInt(y + corner[1])) - top;
        if (px < 0 or py < 0 or px > width or py > height) return false;
        const dx = @max(radius - px, px - (width - radius), 0);
        const dy = @max(radius - py, py - (height - radius), 0);
        if (dx * dx + dy * dy > radius * radius + 1e-9) return false;
    }
    return true;
}

test "the rows fill exactly the pixels inside the rounded corners" {
    for ([_]u32{ 0, 1, 2, 7, 40, 61 }) |width| {
        for ([_]u32{ 0, 1, 2, 11, 12, 33 }) |height| {
            for ([_]u32{ 0, 1, 3, 5, 6, 16, 100 }) |radius| {
                const shape: Rounded = .{ .rect = .{ .x = 3, .y = 5, .width = width, .height = height }, .radius = radius };
                var pixels: Pixels = .{};
                cover(shape, &pixels, Pixels.add);
                for (0..Pixels.side) |y| {
                    for (0..Pixels.side) |x| {
                        std.testing.expectEqual(wholly(shape, x, y), pixels.set[y][x]) catch |err| {
                            std.debug.print("{d}x{d} radius {d} at {d},{d}\n", .{ width, height, radius, x, y });
                            return err;
                        };
                    }
                }
            }
        }
    }
}

test "a square corner is one rectangle and a large radius makes a pill" {
    const Count = struct {
        rects: u32 = 0,
        fn add(self: *@This(), _: Rect) void {
            self.rects += 1;
        }
    };
    const rect: Rect = .{ .x = 0, .y = 0, .width = 60, .height = 20 };
    var square: Count = .{};
    cover(.{ .rect = rect }, &square, Count.add);
    try std.testing.expectEqual(1, square.rects);

    var pill: Pixels = .{};
    cover(.{ .rect = rect, .radius = 10 }, &pill, Pixels.add);
    var larger: Pixels = .{};
    cover(.{ .rect = rect, .radius = 1000 }, &larger, Pixels.add);
    try std.testing.expectEqual(pill, larger);
}

test "only a changed shape is sent" {
    const gpa = std.testing.allocator;
    var manager: u8 = 0;
    var blur: Blur = .{ .kde = @ptrCast(&manager) };
    defer blur.shape.deinit(gpa);
    const card: Rounded = .{ .rect = .{ .x = 8, .y = 8, .width = 200, .height = 60 }, .radius = 12 };
    const bar: Rounded = .{ .rect = .{ .x = 8, .y = 80, .width = 90, .height = 24 }, .radius = 12 };

    try blur.set(gpa, null);
    try std.testing.expect(!blur.takeChange());
    try blur.set(gpa, &.{card});
    try std.testing.expect(blur.takeChange());
    try blur.set(gpa, &.{card});
    try std.testing.expect(!blur.takeChange());
    try blur.set(gpa, &.{ card, bar });
    try std.testing.expect(blur.takeChange());
    try blur.set(gpa, null);
    try std.testing.expect(blur.takeChange());
    try blur.set(gpa, &.{});
    try std.testing.expect(!blur.takeChange());
}

test "a new surface is told the shape again" {
    const gpa = std.testing.allocator;
    var manager: u8 = 0;
    var blur: Blur = .{ .kde = @ptrCast(&manager) };
    defer blur.shape.deinit(gpa);
    blur.release();
    try std.testing.expect(!blur.takeChange());
    try blur.set(gpa, &.{.{ .rect = .{ .x = 0, .y = 0, .width = 10, .height = 10 } }});
    try std.testing.expect(blur.takeChange());
    blur.release();
    try std.testing.expect(blur.takeChange());
}

test "the capability coming and going is announced, and the shape follows it" {
    const gpa = std.testing.allocator;
    var manager: u8 = 0;
    var overlay: Overlay = .{ .gpa = gpa, .display = undefined, .registry = undefined, .placement = .{} };
    defer overlay.events.deinit(gpa);
    defer overlay.blur.shape.deinit(gpa);
    overlay.blur.effects = @ptrCast(&manager);
    const bit = c.EXT_BACKGROUND_EFFECT_MANAGER_V1_CAPABILITY_BLUR;
    try overlay.setBlur(&.{.{ .rect = .{ .x = 0, .y = 0, .width = 10, .height = 10 } }});
    try std.testing.expect(!overlay.canBlur());
    try std.testing.expect(!overlay.blur.takeChange());

    for ([_]u32{ bit, 0, bit }) |flags| {
        onCapabilities(&overlay, null, flags);
        try std.testing.expectEqual(flags == bit, overlay.canBlur());
        try std.testing.expectEqual(Event.blur_changed, overlay.nextEvent());
        try std.testing.expectEqual(Event.frame, overlay.nextEvent());
        try std.testing.expectEqual(flags == bit, overlay.blur.takeChange());
    }
    onCapabilities(&overlay, null, bit);
    try std.testing.expectEqual(null, overlay.nextEvent());
}
