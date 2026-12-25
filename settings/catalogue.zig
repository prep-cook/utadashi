//! Every component in every state, on one page: what the pages are put together from.

const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const strings = @import("strings.zig");
const preferences = @import("preferences");
const button = @import("button.zig");
const popup = @import("popup.zig");
const select = @import("select.zig");
const fonts = @import("fonts.zig");
const color = @import("color.zig");
const results = @import("results.zig");
const message = @import("message.zig");
const segments = @import("segments.zig").segments;
const pageSwitch = @import("segments.zig").pageSwitch;
const Item = @import("segments.zig").Item;
const slider = @import("slider.zig").slider;
const toggle = @import("toggle.zig").toggle;
const Field = @import("field.zig").Field;
const Section = @import("section.zig").Section;
const frame = @import("frame.zig");
const Frame = frame.Frame;

const width = theme.window_width - 2 * theme.box_margin;
const half = (width - theme.s4) / 2;
const states = std.enums.values(frame.State);
const names = [_]strings.Key{ .state_normal, .state_hover, .state_pressed, .state_focus, .state_disabled };

const font_names = [_][]const u8{ "Noto Sans CJK TC", "Noto Serif CJK TC", "Noto Sans Mono CJK TC", "LXGW WenKai TC" };
const found = [_]results.Result{
    .{ .song = "夏日回音", .by = "沈遙 · 夏日回音", .source = "網易雲音樂", .words = true, .length = "4:12", .difference = "相同" },
    .{ .song = "夏日回音", .by = "沈遙 · 夏日回音", .source = "酷狗音樂", .words = true, .length = "4:13", .difference = "長 1 秒" },
    .{ .song = "夏日回音", .by = "沈遙 · 夏日回音", .source = "LRCLIB", .words = false, .length = "4:11", .difference = "短 1 秒", .current = true },
    .{ .song = "夏日回音（翻唱）", .by = "林小滿 · 房間錄音", .source = "酷狗音樂", .words = true, .length = "3:58", .difference = "短 14 秒" },
};

const script_names = [_]strings.Key{ .follow_system, .traditional, .simplified };

/// The values that the live components change.
pub const Catalogue = struct {
    tab: usize = 0,
    style: usize = 0,
    script: usize = 0,
    font: preferences.FontName = (preferences.Settings{}).font,
    font_row: usize = 0,
    size: i32 = theme.catalogue_size,
    opacity: i32 = theme.catalogue_opacity,
    value: u24 = theme.catalogue_color,
    on: bool = true,
    off: bool = false,
    translation: bool = true,
    selected: usize = 0,
    sources: preferences.Sources = (preferences.Settings{}).sources,
    choice: select.Select = .{},
    row_choice: select.Select = .{},
    marked: usize = 0,
    font_choice: fonts.FontSelect = .{ .families = &font_names },
    font_list: fonts.FontList = .{},
    color_choice: color.ColorSelect = .{},
    row_color: color.ColorSelect = .{},
    picker: color.Picker = .{},
    search: Field = .{},

    pub fn init(self: *Catalogue) void {
        self.* = .{};
        self.picker.set(self.value);
        self.search.set("夏日回音");
    }

    pub fn deinit(self: *Catalogue) void {
        self.font_choice.deinit();
        self.font_list.search.deinit();
        self.color_choice.deinit();
        self.row_color.deinit();
        self.picker.hex.deinit();
        self.search.deinit();
    }

    pub fn show(self: *Catalogue, f: Frame) void {
        _ = f.c.open(.{ .width = .fill, .grow = 1, .scroll = true, .padding = .xy(theme.box_margin, theme.s5), .gap = theme.s5 }, null);
        defer f.c.end();
        _ = pageSwitch(f, &self.tab, f.string(.catalogue));
        self.buttons(f);
        self.choices(f);
        self.values(f);
        self.popups(f);
        self.groups(f);
        self.lyrics(f);
        messages(f);
    }

    fn buttons(_: *Catalogue, f: Frame) void {
        band(f, .buttons);
        defer f.c.end();
        for (states, names) |state, name| {
            line(f, name);
            defer f.c.end();
            cell(f, theme.catalogue_cell);
            _ = button.button(f, f.string(.search), .{ .icon = .search, .state = state });
            f.c.end();
            cell(f, theme.catalogue_cell);
            _ = button.button(f, f.string(.retry), .{ .icon = .retry, .state = state });
            f.c.end();
            cell(f, theme.catalogue_half);
            _ = button.button(f, f.string(.use_lyrics), .{ .icon = .check, .primary = true, .state = state });
            f.c.end();
            _ = button.iconButton(f, .down, f.string(.move_down), state);
        }
    }

    fn choices(self: *Catalogue, f: Frame) void {
        band(f, .choices);
        defer f.c.end();
        const styles = [_]Item{ .{ .text = f.string(.frosted) }, .{ .text = f.string(.blur) }, .{ .text = f.string(.clear_style) } };
        const scripts = self.scriptNames(f);
        for (states, names) |state, name| {
            line(f, name);
            defer f.c.end();
            cell(f, theme.catalogue_cell);
            _ = segments(f, &styles, &self.style, .{ .name = f.string(.appearance), .state = state });
            f.c.end();
            cell(f, theme.catalogue_cell);
            if (state == .live) {
                _ = self.choice.show(f, &scripts, &self.script, .{ .name = f.string(.script) });
            } else _ = select.opener(f, scripts[self.script], .{ .name = f.string(.script), .state = state });
            f.c.end();
            _ = slider(f, &self.opacity, .{ .name = f.string(.size), .min = 0, .max = theme.percent, .unit = "%", .state = state });
        }
    }

    fn values(self: *Catalogue, f: Frame) void {
        band(f, .values);
        defer f.c.end();
        for (states, names) |state, name| {
            line(f, name);
            defer f.c.end();
            cell(f, theme.catalogue_cell);
            if (state == .live) {
                _ = self.color_choice.show(f, &self.value, .{ .name = f.string(.sung_text) });
            } else _ = color.opener(f, self.value, .{ .name = f.string(.sung_text), .state = state });
            f.c.end();
            cell(f, theme.catalogue_cell);
            _ = self.search.show(f, .{ .icon = .search, .name = f.string(.song), .width = theme.control_column, .state = state });
            f.c.end();
            cell(f, theme.control_column / 2);
            _ = toggle(f, &self.on, f.string(.show_translation), state);
            f.c.end();
            _ = toggle(f, &self.off, f.string(.show_translation), state);
        }
    }

    fn popups(self: *Catalogue, f: Frame) void {
        band(f, .popups);
        defer f.c.end();
        _ = f.c.open(.{ .direction = .row, .gap = theme.s6 }, null);
        defer f.c.end();
        const scripts = self.scriptNames(f);
        popup.open(f, null, select.list_width, select.listHeight(scripts.len));
        if (select.list(f, f.string(.script), &scripts, self.script, &self.marked, false)) |index| self.script = index;
        f.c.end();
        popup.open(f, null, fonts.list_width, fonts.list_height);
        if (self.font_list.show(f, &([_][]const u8{f.string(.system_font)} ++ font_names), self.font_row)) |index| self.font_row = index;
        f.c.end();
        popup.open(f, null, color.picker_width, color.picker_height);
        _ = self.picker.show(f, &self.value);
        f.c.end();
    }

    fn groups(self: *Catalogue, f: Frame) void {
        band(f, .groups);
        defer f.c.end();
        _ = f.c.open(.{ .direction = .row, .gap = theme.s4 }, null);
        defer f.c.end();
        var left: Section = .begin(f, f.string(.appearance), null, half);
        left.row(.{ .label = f.string(.font) });
        if (self.font_choice.show(f, self.font, .{ .name = f.string(.font) })) |font| self.font = font;
        left.endRow();
        _ = left.slider(null, &self.size, .{ .name = f.string(.size), .min = theme.catalogue_sizes[0], .max = theme.catalogue_sizes[1], .unit = " px" });
        left.row(.{ .label = f.string(.sung_text) });
        _ = self.row_color.show(f, &self.value, .{ .name = f.string(.sung_text) });
        left.endRow();
        left.row(.{ .label = f.string(.script), .hint = f.string(.script_hint) });
        _ = self.row_choice.show(f, &self.scriptNames(f), &self.script, .{ .name = f.string(.script) });
        left.endRow();
        left.end();

        var right: Section = .begin(f, f.string(.lyric_sources), f.string(.search_order), half);
        _ = right.sources(&self.sources);
        if (right.toggle(.{ .label = f.string(.show_translation) }, self.translation)) |on| self.translation = on;
        right.end();
    }

    fn lyrics(self: *Catalogue, f: Frame) void {
        band(f, .results);
        defer f.c.end();
        _ = results.list(f, f.counted(.results_found, found.len), &found, &self.selected, width, theme.result_rows * theme.result_height);
        for (states[1 .. states.len - 1], names[1 .. names.len - 1]) |state, name| {
            var result = found[1];
            result.song = f.string(name);
            _ = results.row(f, result, width, false, false, state);
        }
    }

    fn scriptNames(_: *Catalogue, f: Frame) [script_names.len][]const u8 {
        var all: [script_names.len][]const u8 = undefined;
        for (&all, script_names) |*name, key| name.* = f.string(key);
        return all;
    }
};

fn messages(f: Frame) void {
    band(f, .messages);
    defer f.c.end();
    _ = f.c.open(.{ .direction = .row, .width = .{ .px = width }, .wrap_rows = theme.s5 }, null);
    defer f.c.end();
    for (std.enums.values(message.Kind), theme.catalogue_messages) |kind, room| {
        _ = f.c.open(.{ .align_items = .center, .width = .{ .px = room } }, null);
        defer f.c.end();
        _ = message.message(f, kind);
    }
}

/// Opens a part of the page under its title.
fn band(f: Frame, title: strings.Key) void {
    _ = f.c.open(.{ .gap = theme.s2 }, null);
    f.text(f.string(title), .{ .medium = true });
}

/// Opens a row whose first column names the state of what follows.
fn line(f: Frame, name: strings.Key) void {
    _ = f.c.open(.{ .direction = .row, .align_items = .center, .height = .{ .px = theme.row } }, null);
    f.text(f.string(name), .{ .type = theme.small, .dim = true, .width = theme.catalogue_names });
}

fn cell(f: Frame, size: f32) void {
    _ = f.c.open(.{ .width = .{ .px = size } }, null);
}
