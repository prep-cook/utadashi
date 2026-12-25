//! The panel as it looks with the settings of the window, over the desktop's wallpaper: three
//! pictures, one over the other, of which a change makes only those anew that it shows in.

const std = @import("std");
const ui = @import("nanoui").ui;
const types = @import("types");
const paint = @import("paint");
const link = @import("link");
const Settings = @import("preferences").Settings;
const theme = @import("theme.zig");
const picture = @import("picture.zig");
const float = picture.float;
const Frame = @import("frame.zig").Frame;
const Picture = picture.Picture;
const strings = @import("strings.zig");

const line = "青い風が吹く坂道";
const previous = "同じ空を見ていた";
const next = "小さな灯りを数えていた";

/// The panel the preview shows with these settings.
pub fn sample(settings: *const Settings, language: strings.Language, blurs: bool) types.Panel {
    return .{
        .content = .{ .lyric = .{
            .text = line,
            .sung = .{ .to = line.len, .fraction = theme.preview_sung },
            .translation = if (settings.translation) strings.get(language, .sample_translation) else null,
        } },
        .context = if (settings.context) .{ .previous = previous, .next = next } else null,
        .style = settings.style(),
        .blurred = blurs,
    };
}

/// All that the preview depends on.
const Subject = struct {
    behind: Behind,
    /// Pixels for a logical one.
    scale: f32,
    /// Of the sample translation.
    language: strings.Language,
    /// Without what the panel does not show.
    settings: Settings,
    blurs: bool,
    /// The logical width of the panel's output, where it is told.
    output_width: ?u32,
    /// Null when nothing is blurred behind the panel.
    strength: ?u8,
};

/// What the picture behind the panel depends on.
const Behind = struct {
    width: usize,
    height: usize,
    /// Null is the wallpaper.
    plain: ?u24,
};

/// What the picture of the blur depends on.
const Blurred = struct { behind: Behind, shape: picture.Shape, scale: f32, strength: u8 };

/// One of the pictures, with its place in pixels.
const Layer = struct {
    name: []const u8,
    shown: bool = false,
    picture: Picture = .{},
    x: isize = 0,
    y: isize = 0,
    /// Counts what was drawn in it: nanoui knows a new picture by its name.
    count: usize = 0,

    /// Makes room for a new picture, which is drawn in the memory of the last one.
    fn renew(self: *Layer, gpa: std.mem.Allocator, x: isize, y: isize, width: usize, height: usize) !Picture {
        try self.picture.resize(gpa, width, height);
        self.shown = true;
        self.x = x;
        self.y = y;
        self.count += 1;
        return self.picture;
    }

    fn show(self: *const Layer, c: *ui.Context, scale: f32) void {
        if (!self.shown) return;
        _ = c.open(.{ .absolute = true, .offset = .{ .x = float(self.x) / scale, .y = float(self.y) / scale } }, null);
        defer c.end();
        _ = ui.image(c, .{
            .key = c.print("{s} {d}", .{ self.name, self.count }),
            .source = .{ .pixels = .{ .bgra = self.picture.bytes, .width = @intCast(self.picture.width), .height = @intCast(self.picture.height) } },
            .box = .{ .w = float(self.picture.width) / scale, .h = float(self.picture.height) / scale },
            .radius = 0,
        });
    }
};

pub const Preview = struct {
    gpa: std.mem.Allocator,
    painter: paint.Painter,
    drawn: ?Subject = null,
    /// Pixels of the preview for a logical one of the panel, as last drawn.
    scale: f32 = 0,
    blurred: ?Blurred = null,
    behind: Layer = .{ .name = "behind" },
    blur: Layer = .{ .name = "blur" },
    panel: Layer = .{ .name = "panel" },

    pub fn init(gpa: std.mem.Allocator) Preview {
        return .{ .gpa = gpa, .painter = .init() };
    }

    pub fn deinit(self: *Preview) void {
        self.painter.deinit();
        for ([_]*Layer{ &self.behind, &self.blur, &self.panel }) |layer| layer.picture.deinit(self.gpa);
    }

    /// A box of `width` by `height`. It is drawn anew only when `state` shows it differently.
    pub fn show(self: *Preview, f: Frame, state: *const link.State, wallpaper: ?ui.DecodedImage, width: f32, height: f32) void {
        const c = f.c;
        _ = c.open(.{ .width = .{ .px = width }, .height = .{ .px = height }, .background = f.colors.trough, .clip = true }, null);
        defer c.end();
        // The layers hold their pixels, so nanoui needs no copies to pack them again.
        ui.imageLimits(c, .{ .picture_side = theme.preview_side, .atlas_side = theme.preview_atlas, .decoded_bytes = 0 });
        var settings = state.settings;
        settings.script = (Settings{}).script;
        settings.sources = (Settings{}).sources;
        settings.language = (Settings{}).language;
        // On a very large window it has fewer pixels than the screen.
        const scale = @min(c.scale, theme.preview_side / width, theme.preview_side / height);
        const subject: Subject = .{
            .behind = .{
                .width = @intFromFloat(@round(width * scale)),
                .height = @intFromFloat(@round(height * scale)),
                .plain = if (wallpaper == null) theme.rgb(f.colors.trough) else null,
            },
            .scale = scale,
            .language = f.language,
            .settings = settings,
            .blurs = state.blurs,
            .output_width = state.output_width,
            .strength = if (state.blurs and settings.material != .clear) state.blur_strength orelse theme.blur_default else null,
        };
        if (!std.meta.eql(self.drawn, subject)) {
            self.draw(subject, wallpaper) catch |err| return std.log.warn("no preview: {t}", .{err});
            self.drawn = subject;
        }
        for ([_]*const Layer{ &self.behind, &self.blur, &self.panel }) |layer| layer.show(c, scale);
    }

    fn draw(self: *Preview, subject: Subject, wallpaper: ?ui.DecodedImage) !void {
        const behind = subject.behind;
        if (self.drawn == null or !std.meta.eql(self.drawn.?.behind, behind)) {
            const pixels = try self.behind.renew(self.gpa, 0, 0, behind.width, behind.height);
            if (wallpaper) |image| try pixels.cover(self.gpa, image) else pixels.fill(.hex(behind.plain.?));
        }
        const settings = &subject.settings;
        var panel = sample(settings, subject.language, subject.blurs);
        // The scale is that of the largest size, so that every size looks different.
        var largest = panel;
        largest.style.size = types.Style.size_max;
        const most = self.cardOf(&largest, subject.output_width);
        // Last, so that the painter holds this one for `draw`.
        const card = self.cardOf(&panel, subject.output_width);
        const card_width = float(card.width);
        const card_height = float(card.height);
        const width = float(behind.width);
        const height = float(behind.height);
        const margin = 2 * theme.preview_margin * subject.scale;
        const scale = @min(subject.scale, (width - margin) / float(most.width), (height - margin) / float(most.height));
        self.scale = scale;
        if (scale <= 0) {
            self.panel.shown = false;
            return self.drawBlur(null);
        }

        const spots: paint.Spots = .around(.{ .card = .{ .x = 0, .y = 0, .width = card_width, .height = card_height } }, 0, paint.barWidth(panel), 0, null);
        const at = spots.cardAt(panel.change);
        const left = @round((width - card_width * scale) / 2 - @as(f32, @floatCast(at.x)) * scale);
        const top = @round((height - card_height * scale) / 2 - @as(f32, @floatCast(at.y)) * scale);
        const surface = spots.size();
        const drawing = try self.panel.renew(self.gpa, @intFromFloat(left), @intFromFloat(top), @intFromFloat(@ceil(float(surface.width) * scale)), @intFromFloat(@ceil(float(surface.height) * scale)));
        self.painter.draw(.{
            .pixels = drawing.bytes,
            .width = @intCast(drawing.width),
            .height = @intCast(drawing.height),
            .stride = @intCast(drawing.width * theme.pixel_bytes),
            .scale = scale,
        }, panel, spots);

        const strength = subject.strength orelse return self.drawBlur(null);
        const shape = paint.blurShapes(panel, spots).card orelse return self.drawBlur(null);
        try self.drawBlur(.{ .behind = behind, .scale = scale, .strength = strength, .shape = .{
            .x = left + @as(f32, @floatCast(shape.x)) * scale,
            .y = top + @as(f32, @floatCast(shape.y)) * scale,
            .width = @as(f32, @floatCast(shape.width)) * scale,
            .height = @as(f32, @floatCast(shape.height)) * scale,
            .radius = @as(f32, @floatCast(shape.radius)) * scale,
        } });
    }

    /// The card of `panel`, sized as on an output `width` wide. While none is told, the
    /// card takes whatever the sample needs.
    fn cardOf(self: *Preview, panel: *types.Panel, width: ?u32) types.Size {
        const output = width orelse return self.painter.prepare(panel.*, theme.preview_room).card;
        return self.painter.prepareOn(panel, output).card;
    }

    fn drawBlur(self: *Preview, wanted: ?Blurred) !void {
        if (std.meta.eql(self.blurred, wanted)) return;
        self.blur.shown = false;
        self.blurred = null;
        const it = wanted orelse return;
        const box = it.shape.box(self.behind.picture);
        const patch = try self.blur.renew(self.gpa, @intCast(box.x), @intCast(box.y), box.width, box.height);
        try picture.blur(self.gpa, self.behind.picture, it.shape, it.strength, it.scale, patch);
        self.blurred = wanted;
    }
};
