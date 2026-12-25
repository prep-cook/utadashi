//! The pages of the settings window. Each control shows one value of `Choices` and
//! reports what a person does with it.

const std = @import("std");
const types = @import("types");
const preferences = @import("preferences");
const words = @import("text");
const theme = @import("theme.zig");
const strings = @import("strings.zig");
const segments = @import("segments.zig");
const ColorSelect = @import("color.zig").ColorSelect;
const FontSelect = @import("fonts.zig").FontSelect;
const Section = @import("section.zig").Section;
const Select = @import("select.zig").Select;
const Frame = @import("frame.zig").Frame;
const Choices = @import("choices.zig").Choices;

const cell = (theme.window_width - 2 * theme.box_margin - theme.s4) / 2;

/// What the controls keep between frames.
pub const Controls = struct {
    font: FontSelect = .{},
    sung: ColorSelect = .{},
    unsung: ColorSelect = .{},
    card: ColorSelect = .{},
    script: Select = .{},
    language: Select = .{},
    screen: Select = .{},

    pub fn deinit(self: *Controls) void {
        self.font.deinit();
        self.sung.deinit();
        self.unsung.deinit();
        self.card.deinit();
    }

    pub fn appearance(self: *Controls, f: Frame, choices: *Choices) void {
        const settings = &choices.shown.settings;
        var text: Section = .begin(f, f.string(.text_group), null, cell);
        text.row(.{ .label = f.string(.font) });
        if (self.font.show(f, settings.font, .{ .name = f.string(.font) })) |font| choices.change(.{ .font = font }, .set);
        text.endRow();
        var size: i32 = @intFromFloat(@round(settings.size));
        const sized = text.slider(null, &size, .{ .name = f.string(.size), .min = types.Style.size_min, .max = types.Style.size_max, .unit = " px" });
        choices.change(.{ .size = @floatFromInt(size) }, sized);
        colorRow(&text, .sung_text, &self.sung, choices, .accent);
        colorRow(&text, .unsung_text, &self.unsung, choices, .text);
        text.end();

        var card: Section = .begin(f, f.string(.background), null, cell);
        const blurs = choices.shown.blurs;
        card.row(.{ .label = f.string(.style), .hint = if (blurs) null else f.string(.blur_off) });
        const styles = [_]segments.Item{ .{ .text = f.string(.frosted) }, .{ .text = f.string(.blur) }, .{ .text = f.string(.clear_style) } };
        // Without the desktop's blur every style is the last one.
        var style: usize = @backingInt(if (blurs) settings.material else .clear);
        if (segments.segments(f, &styles, &style, .{ .name = f.string(.style), .state = if (blurs) .live else .disabled })) {
            choices.change(.{ .material = @fromBackingInt(@intCast(style)) }, .set);
        }
        card.endRow();
        colorRow(&card, .card_color, &self.card, choices, .background);
        var clear: i32 = @intFromFloat(@round((1 - settings.opacity) * theme.percent));
        const cleared = card.slider(null, &clear, .{ .name = f.string(.transparency), .min = 0, .max = theme.percent, .unit = "%" });
        choices.change(.{ .opacity = 1 - @as(f32, @floatFromInt(clear)) / theme.percent }, cleared);
        // KWin's own setting.
        var strength: i32 = choices.shown.blur_strength orelse theme.blur_default;
        const set = card.slider(f.string(.whole_desktop), &strength, .{ .name = f.string(.blur_strength), .min = 1, .max = theme.blurs.len, .state = if (choices.strengthWorks()) .live else .disabled });
        choices.put(.{ .blur_strength = @intCast(strength) }, set);
        card.end();
    }

    pub fn lyrics(self: *Controls, f: Frame, choices: *Choices) void {
        const settings = &choices.shown.settings;
        var display: Section = .begin(f, f.string(.display), null, cell);
        if (display.toggle(.{ .label = f.string(.show_translation) }, settings.translation)) |on| choices.change(.{ .translation = on }, .set);
        if (display.toggle(.{ .label = f.string(.show_context) }, settings.context)) |on| choices.change(.{ .context = on }, .set);
        display.row(.{ .label = f.string(.script), .hint = f.string(.script_hint) });
        const scripts = [_][]const u8{ f.string(.follow_system), f.string(.traditional), f.string(.simplified), f.string(.as_is) };
        var script: usize = @backingInt(settings.script);
        if (self.script.show(f, &scripts, &script, .{ .name = f.string(.script) })) choices.change(.{ .script = @fromBackingInt(@intCast(script)) }, .set);
        display.endRow();
        var shift = settings.overall_shift;
        if (display.timing(.{ .label = f.string(.overall_timing), .hint = f.string(.every_song) }, &shift)) choices.change(.{ .overall_shift = shift }, .set);
        display.end();

        var order: Section = .begin(f, f.string(.lyric_sources), f.string(.search_order), cell);
        var sources = settings.sources;
        if (order.sources(&sources)) choices.change(.{ .sources = sources }, .set);
        order.end();
    }

    pub fn panel(self: *Controls, f: Frame, choices: *Choices) void {
        const shown = &choices.shown;
        var shape: Section = .begin(f, f.string(.shape), null, cell);
        if (shape.toggle(.{ .label = f.string(.fixed_width) }, shown.settings.fixed_width)) |on| choices.change(.{ .fixed_width = on }, .set);
        var width: i32 = @intFromFloat(@round(shown.settings.width * theme.percent));
        const widened = shape.slider(null, &width, .{ .name = f.string(.max_width), .min = @round(types.Style.width_min * theme.percent), .max = @round(types.Style.width_max * theme.percent), .unit = "%" });
        choices.change(.{ .width = @as(f32, @floatFromInt(width)) / theme.percent }, widened);
        var corners: i32 = @intFromFloat(@round(shown.settings.radius * theme.percent));
        const rounded = shape.slider(null, &corners, .{ .name = f.string(.corners), .min = 0, .max = theme.percent, .unit = "%" });
        choices.change(.{ .radius = @as(f32, @floatFromInt(corners)) / theme.percent }, rounded);
        shape.end();

        var position: Section = .begin(f, f.string(.position_group), null, cell);
        position.row(.{ .label = f.string(.screen) });
        if (self.screen.named(f, shown.outputs, shown.output, .{ .name = f.string(.screen) })) |name| choices.put(.{ .output = name }, .set);
        position.endRow();
        const reset = words.get(f.language, .menu_reset_position);
        if (position.button(.{ .label = f.string(.position) }, f.string(.reset), .{ .name = reset })) choices.put(.reset_position, .set);
        if (position.toggle(.{ .label = f.string(.lock), .hint = f.string(.clicks_through) }, shown.locked)) |on| choices.put(.{ .lock = on }, .set);
        position.end();
    }

    pub fn general(self: *Controls, f: Frame, choices: *Choices) void {
        const shown = &choices.shown;
        var spoken: Section = .begin(f, f.string(.language_group), null, cell);
        spoken.row(.{ .label = f.string(.language) });
        // Each in its own language, for a person who cannot read the one that is set.
        const names = [_][]const u8{ f.string(.follow_system), "繁體中文", "简体中文", "English" };
        const languages = [_]preferences.Language{ .system, .zh_tw, .zh_cn, .en };
        var language = std.mem.findScalar(preferences.Language, &languages, shown.settings.language).?;
        if (self.language.show(f, &names, &language, .{ .name = f.string(.language) })) choices.change(.{ .language = languages[language] }, .set);
        spoken.endRow();
        spoken.end();

        var startup: Section = .begin(f, f.string(.startup), null, cell);
        if (startup.toggle(.{ .label = f.string(.autostart) }, shown.autostart)) |on| choices.put(.{ .autostart = on }, .set);
        startup.end();
    }
};

fn colorRow(section: *Section, label: strings.Key, select: *ColorSelect, choices: *Choices, comptime setting: std.meta.Tag(preferences.Change)) void {
    const f = section.f;
    section.row(.{ .label = f.string(label) });
    defer section.endRow();
    var value = @field(choices.shown.settings, @tagName(setting));
    const change = select.show(f, &value, .{ .name = f.string(label) });
    choices.change(@unionInit(preferences.Change, @tagName(setting), value), change);
}
