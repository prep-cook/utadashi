//! A pane of glass with its shadow, rendered once and copied into each frame: the fill,
//! a rim or a hairline inside the edge, and the shadow around the outside.

const std = @import("std");
const c = @import("c");
const types = @import("types");
const tokens = @import("tokens.zig");
const shapes = @import("shapes.zig");
const blit = @import("blit.zig");
const shadows = @import("shadow.zig");

/// Everything a pane's pixels depend on. Lengths are buffer pixels.
pub const Spec = struct {
    width: u32,
    height: u32,
    radius: f64,
    scale: f64,
    fill: tokens.Color,
    finish: tokens.Finish = .{},
};

/// The pixels of a pane and the margins around its shape.
pub const Pane = struct {
    spec: Spec,
    pixels: []u32,
    width: u32,
    height: u32,
    /// Where the shape starts; the right margin equals the left one.
    left: u32,
    top: u32,

    pub fn render(spec: Spec) Pane {
        const left: u32 = @round(tokens.margin_x * spec.scale);
        const top: u32 = @round(tokens.margin_top * spec.scale);
        const width = spec.width + 2 * left;
        const height = spec.height + top + @as(u32, @round(tokens.margin_bottom * spec.scale));
        const pane: Pane = .{
            .spec = spec,
            .pixels = blit.alloc(u32, @as(usize, width) * height),
            .width = width,
            .height = height,
            .left = left,
            .top = top,
        };
        pane.castShadow();
        const surface = pane.cairoSurface();
        defer c.cairo_surface_destroy(surface);
        const cr = c.cairo_create(surface).?;
        defer c.cairo_destroy(cr);
        pane.paintGlass(cr);
        c.cairo_surface_flush(surface);
        return pane;
    }

    pub fn deinit(self: Pane) void {
        std.heap.c_allocator.free(self.pixels);
    }

    /// Over the pane's own pixels, so it lasts no longer than they do.
    pub fn cairoSurface(self: Pane) *c.cairo_surface_t {
        return c.cairo_image_surface_create_for_data(
            @ptrCast(self.pixels.ptr),
            c.CAIRO_FORMAT_ARGB32,
            @intCast(self.width),
            @intCast(self.height),
            @intCast(self.width * @sizeOf(u32)),
        ).?;
    }

    /// The shadow of the shape, cut away under the shape itself: the glass is translucent.
    fn castShadow(self: Pane) void {
        const stride: u32 = @intCast(c.cairo_format_stride_for_width(c.CAIRO_FORMAT_A8, @intCast(self.width)));
        const coverage: blit.Mask = .init(self.width, self.height, stride);
        defer coverage.deinit();
        const surface = c.cairo_image_surface_create_for_data(coverage.pixels.ptr, c.CAIRO_FORMAT_A8, @intCast(self.width), @intCast(self.height), @intCast(stride)).?;
        defer c.cairo_surface_destroy(surface);
        const cr = c.cairo_create(surface).?;
        defer c.cairo_destroy(cr);
        self.shape(cr, 0);
        c.cairo_fill(cr);
        c.cairo_surface_flush(surface);
        const shadow = shadows.cast(coverage, tokens.glass_shadow, self.spec.scale);
        defer shadow.deinit();
        for (0..self.height) |y| {
            for (self.pixels[y * self.width ..][0..self.width], shadow.row(y), coverage.row(y)) |*pixel, value, covered| {
                const outside = tokens.channel_max - @as(u32, covered);
                pixel.* = blit.premultiplied(tokens.glass_shadow.rgb, @as(f64, @floatFromInt(value * outside)) / (tokens.channel_max * tokens.channel_max));
            }
        }
    }

    /// The shape's outline, `inset` pixels in from its edge.
    fn shape(self: Pane, cr: *c.cairo_t, inset: f64) void {
        shapes.roundedPath(
            cr,
            @as(f64, @floatFromInt(self.left)) + inset,
            @as(f64, @floatFromInt(self.top)) + inset,
            @as(f64, @floatFromInt(self.spec.width)) - 2 * inset,
            @as(f64, @floatFromInt(self.spec.height)) - 2 * inset,
            self.spec.radius - inset,
        );
    }

    fn paintGlass(self: Pane, cr: *c.cairo_t) void {
        shapes.setColor(cr, self.spec.fill);
        for (0..self.spec.finish.coats) |_| {
            self.shape(cr, 0);
            c.cairo_fill(cr);
        }
        if (self.spec.finish.rim) self.paintRim(cr);
        if (self.spec.finish.hairline) self.paintHairline(cr);
    }

    fn paintRim(self: Pane, cr: *c.cairo_t) void {
        c.cairo_save(cr);
        defer c.cairo_restore(cr);
        self.shape(cr, 0);
        c.cairo_clip_preserve(cr);
        c.cairo_set_line_width(cr, tokens.rim * self.spec.scale);
        shapes.setColor(cr, .{ .rgb = self.spec.fill.rgb, .alpha = tokens.rim_alpha });
        c.cairo_stroke(cr);
    }

    fn paintHairline(self: Pane, cr: *c.cairo_t) void {
        // Whole pixels, so the line stays one tone at a fractional scale.
        const width = @max(@floor(tokens.hairline * self.spec.scale), 1);
        c.cairo_set_fill_rule(cr, c.CAIRO_FILL_RULE_EVEN_ODD);
        self.shape(cr, 0);
        self.shape(cr, width);
        shapes.setColor(cr, .{ .rgb = tokens.glass_light, .alpha = tokens.hairline_alpha });
        c.cairo_fill(cr);
        // What the shape does not cover of itself moved down is the top edge.
        self.shape(cr, 0);
        c.cairo_clip(cr);
        self.shape(cr, 0);
        c.cairo_translate(cr, 0, width);
        self.shape(cr, 0);
        c.cairo_translate(cr, 0, -width);
        shapes.setColor(cr, .{ .rgb = tokens.glass_light, .alpha = tokens.hairline_top_alpha });
        c.cairo_fill(cr);
    }

    /// Writes every pixel of `target`: this pane with its shape at `x`, `y`, made `width`
    /// wide by repeating the middle column, and nothing around it. A rounded shape with its
    /// shadow is the same in every column once both ends are passed. `x` and `width` may
    /// fall between pixels: each end is then spread over the two it lies across.
    pub fn cover(self: Pane, target: blit.Target, x: f64, y: i32, width: f64) void {
        const outer: f64 = @floatFromInt(self.width - self.spec.width);
        const from_left = x - @as(f64, @floatFromInt(self.left));
        const to_right = from_left + outer + width;
        const start: i64 = @floor(from_left);
        const end: i64 = @floor(to_right);
        const early = blit.share(from_left - @floor(from_left));
        const late = blit.share(to_right - @floor(to_right));
        // How much of each end is copied; the rest is the middle column.
        const total = end - start;
        const near: usize = @intCast(@min(self.width / 2, @divTrunc(total, 2)));
        const far: usize = @intCast(@min(self.width - self.width / 2, total - @as(i64, @intCast(near))));
        for (0..target.height) |line| {
            const out = target.row(line);
            const from = @as(i64, @intCast(line)) - y + self.top;
            if (from < 0 or from >= self.height) {
                @memset(out, 0);
                continue;
            }
            const in = self.pixels[@as(usize, @intCast(from)) * self.width ..][0..self.width];
            @memset(out[0..within(start, out.len)], 0);
            @memset(out[within(end + @intFromBool(late > 0), out.len)..], 0);
            @memset(out[within(start + @as(i64, @intCast(near)), out.len)..within(end - @as(i64, @intCast(far)), out.len)], in[self.width / 2]);
            put(out, start, in, 0, near + @intFromBool(early > 0), early);
            put(out, end - self.width, in, self.width - far, self.width + @intFromBool(late > 0), late);
        }
    }
};

fn within(at: i64, length: usize) usize {
    return @intCast(std.math.clamp(at, 0, @as(i64, @intCast(length))));
}

/// Writes the columns `first..last` of `source` moved right to `at` and the share `over`
/// of a pixel more, leaving out what falls outside `out`. One column past the end
/// takes what the last one spills.
fn put(out: []u32, at: i64, source: []const u32, first: usize, last: usize, over: u8) void {
    if (over == 0) {
        const low = within(at + @as(i64, @intCast(first)), out.len);
        const high = within(at + @as(i64, @intCast(last)), out.len);
        if (high > low) @memcpy(out[low..high], source[@intCast(@as(i64, @intCast(low)) - at)..][0 .. high - low]);
        return;
    }
    for (first..last) |column| {
        const to = at + @as(i64, @intCast(column));
        if (to < 0 or to >= out.len) continue;
        const here = if (column < source.len) source[column] else 0;
        const before = if (column > 0) source[column - 1] else 0;
        out[@intCast(to)] = blit.between(here, before, over);
    }
}

test "the shadow is around the shape and not under it" {
    const pane: Pane = .render(.{ .width = 131, .height = 80, .radius = 20, .scale = 1, .fill = .{ .rgb = 0x204060, .alpha = 0.3 }, .finish = .{ .hairline = true } });
    defer pane.deinit();
    const at = struct {
        fn alpha(of: Pane, x: u32, y: u32) u32 {
            return of.pixels[y * of.width + x] >> 24;
        }
    };
    const middle = pane.width / 2;
    // Away from the hairline there is the fill alone.
    try std.testing.expectEqual(76, at.alpha(pane, middle, pane.top + 60));
    try std.testing.expectEqual(76, at.alpha(pane, middle, pane.top + pane.spec.height - 3));
    try std.testing.expect(at.alpha(pane, middle, pane.top + pane.spec.height + 2) > 40);
    try std.testing.expect(at.alpha(pane, pane.left - 3, pane.top + 50) > 0);
    try std.testing.expectEqual(76, at.alpha(pane, middle, pane.top + 4));
    // The hairline is brighter at the top than at the bottom.
    try std.testing.expect(at.alpha(pane, middle, pane.top) > at.alpha(pane, middle, pane.top + pane.spec.height - 1));
    try std.testing.expect(at.alpha(pane, middle, pane.top + pane.spec.height - 1) > 77);
}

test "a pane covers the target, stretched or cut to the width asked for" {
    var spec: Spec = .{ .width = 131, .height = 80, .radius = 20, .scale = 1, .fill = .{ .rgb = 0x204060, .alpha = 0.3 } };
    const pane: Pane = .render(spec);
    defer pane.deinit();
    // A card can round to a pixel less than the pane was rendered for.
    for ([_]u32{ 300, 130 }) |width| {
        spec.width = width;
        const exact: Pane = .render(spec);
        defer exact.deinit();
        const pixels = try std.testing.allocator.alloc(u32, @as(usize, exact.width + 4) * exact.height);
        defer std.testing.allocator.free(pixels);
        @memset(pixels, 0xdeadbeef);
        const target: blit.Target = .{ .pixels = pixels, .width = exact.width + 4, .height = exact.height, .stride = exact.width + 4 };
        pane.cover(target, @floatFromInt(exact.left + 2), @intCast(exact.top), @floatFromInt(width));
        for (0..exact.height) |y| {
            const row = target.row(y);
            try std.testing.expectEqualSlices(u32, &.{ 0, 0 }, row[0..2]);
            try std.testing.expectEqualSlices(u32, &.{ 0, 0 }, row[row.len - 2 ..]);
            for (row[2..][0..exact.width], exact.pixels[y * exact.width ..][0..exact.width]) |a, b| {
                for (std.mem.asBytes(&a), std.mem.asBytes(&b)) |p, q| try std.testing.expect(@max(p, q) - @min(p, q) <= 1);
            }
        }
    }
}

test "a card much narrower than the pane keeps both of its ends" {
    const pane: Pane = .render(.{ .width = 131, .height = 80, .radius = 20, .scale = 1, .fill = .{ .rgb = 0x204060, .alpha = 0.3 } });
    defer pane.deinit();
    const width = 40 + 2 * pane.left;
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, width) * pane.height);
    defer std.testing.allocator.free(pixels);
    pane.cover(.{ .pixels = pixels, .width = width, .height = pane.height, .stride = width }, @floatFromInt(pane.left), @intCast(pane.top), 40);
    const row = pixels[(pane.top + 60) * width ..][0..width];
    for (row, 0..) |pixel, x| try std.testing.expectApproxEqAbs(@as(f64, @floatFromInt(pixel >> 24)), @as(f64, @floatFromInt(row[width - 1 - x] >> 24)), 1);
}

test "a side between two pixels is spread over both, and one on a pixel is copied" {
    const pane: Pane = .render(.{ .width = 60, .height = 40, .radius = 8, .scale = 1, .fill = .{ .rgb = 0xffffff, .alpha = 1 } });
    defer pane.deinit();
    const width = pane.width + 4;
    const pixels = blit.alloc(u32, width * pane.height);
    defer std.heap.c_allocator.free(pixels);
    const target: blit.Target = .{ .pixels = pixels, .width = width, .height = pane.height, .stride = width };
    const row = target.row(pane.top + 20);
    const at = pane.left + 1;
    pane.cover(target, @floatFromInt(at), @intCast(pane.top), 60);
    try std.testing.expectEqual(255, row[at] >> 24);
    const outside = row[at - 1];
    // Half a pixel to the right, the side is half in each.
    pane.cover(target, @as(f64, @floatFromInt(at)) + 0.5, @intCast(pane.top), 60);
    try std.testing.expectApproxEqAbs(@as(f64, @floatFromInt((outside >> 24) + 255)) / 2, @as(f64, @floatFromInt(row[at] >> 24)), 1);
    try std.testing.expectApproxEqAbs(@as(f64, @floatFromInt(row[at] >> 24)), @as(f64, @floatFromInt(row[at + 60] >> 24)), 2);
}

/// `spec` filled and finished as the card of `style` is.
fn paneOf(style: types.Style, spec: Spec) Pane {
    const palette: tokens.Palette = .of(style, true);
    var of = spec;
    of.fill = palette.card;
    of.finish = palette.finish;
    return .render(of);
}

test "the three materials give different pixels at the same opacity" {
    const spec: Spec = .{ .width = 121, .height = 80, .radius = 20, .scale = 1, .fill = undefined };
    var panes: [3]Pane = undefined;
    for (&panes, std.enums.values(types.Material)) |*pane, material| pane.* = paneOf(.{ .opacity = 0.3, .material = material }, spec);
    defer for (panes) |pane| pane.deinit();
    for (panes, 0..) |first, index| {
        for (panes[index + 1 ..]) |second| try std.testing.expect(!std.mem.eql(u32, first.pixels, second.pixels));
    }
    const frosted, const blurred, const clear = panes;
    const middle = (frosted.top + 40) * frosted.width + frosted.width / 2;
    // Milk laid twice: lighter and more solid.
    try std.testing.expectApproxEqAbs(130, @as(f64, @floatFromInt(frosted.pixels[middle] >> 24)), 1);
    try std.testing.expect((frosted.pixels[middle] & 0xff) > (blurred.pixels[middle] & 0xff));
    // The rim is at the edge only.
    const edge = blurred.top * blurred.width + blurred.width / 2;
    try std.testing.expectEqual(clear.pixels[middle], blurred.pixels[middle]);
    try std.testing.expect(blurred.pixels[edge] >> 24 > clear.pixels[edge] >> 24);
    try std.testing.expectEqual(clear.pixels[middle], clear.pixels[edge]);
}

test "a pane twice as wide has the same ends and middle" {
    for (std.enums.values(types.Material)) |material| {
        const style: types.Style = .{ .opacity = 0.3, .material = material };
        // The least card a pane is rendered for, as in `Painter`, and twice that.
        var spec: Spec = .{ .width = 121, .height = 80, .radius = 20, .scale = 1, .fill = undefined };
        const narrow = paneOf(style, spec);
        defer narrow.deinit();
        spec.width *= 2;
        const wide = paneOf(style, spec);
        defer wide.deinit();
        const end = narrow.width / 2;
        for (0..narrow.height) |y| {
            const few = narrow.pixels[y * narrow.width ..][0..narrow.width];
            const many = wide.pixels[y * wide.width ..][0..wide.width];
            for (many, 0..) |pixel, x| {
                const from = if (x < end) x else if (x >= many.len - end) x - (many.len - few.len) else end;
                // The wide blur of the shadow still changes by one step this far from a corner.
                for (std.mem.asBytes(&pixel), std.mem.asBytes(&few[from])) |p, q| try std.testing.expect(@max(p, q) - @min(p, q) <= 1);
            }
        }
    }
}
