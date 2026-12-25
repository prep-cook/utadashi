//! The settings window: the switch between its pages, the preview and the pages.

const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const strings = @import("strings.zig");
const pages = @import("pages.zig");
const Choices = @import("choices.zig").Choices;
const Frame = @import("frame.zig").Frame;
const Preview = @import("preview.zig").Preview;
const segments = @import("segments.zig");

pub const Window = struct {
    choices: Choices,
    /// For the language "system".
    system: strings.Language,
    page: usize = 0,
    preview: Preview,
    controls: pages.Controls = .{},

    /// Takes over `choices`.
    pub fn init(gpa: std.mem.Allocator, choices: Choices, system: strings.Language) Window {
        return .{ .choices = choices, .system = system, .preview = .init(gpa) };
    }

    pub fn deinit(self: *Window) void {
        self.controls.deinit();
        self.preview.deinit();
        self.choices.deinit();
    }

    /// As it was at first, for a window that is opened again.
    pub fn reset(self: *Window) void {
        const gpa = self.preview.gpa;
        self.controls.deinit();
        self.preview.deinit();
        self.* = .init(gpa, self.choices, self.system);
    }

    pub fn language(self: *const Window) strings.Language {
        return self.choices.shown.settings.language.resolve(self.system);
    }

    /// What is below the title bar.
    pub fn show(self: *Window, f: Frame, wallpaper: ?ui.DecodedImage) void {
        const c = f.c;
        if (!c.input.down) self.choices.letGo();
        self.pageSwitch(f);
        const rest = c.size.h - theme.title_bar_height - theme.page_switch - theme.page_height;
        if (rest > 0) self.preview.show(f, &self.choices.shown, wallpaper, c.size.w, rest);

        _ = c.open(.{ .width = .fill, .height = .{ .px = theme.page_height }, .padding = .xy(0, theme.s5) }, null);
        defer c.end();
        // As high as the higher of the two frames in it, which the other one fills too.
        _ = c.open(.{ .direction = .row, .align_items = .stretch, .justify = .center, .gap = theme.s4, .width = .fill }, null);
        defer c.end();
        ui.keyInt(c, self.page);
        switch (self.page) {
            0 => self.controls.appearance(f, &self.choices),
            1 => self.controls.lyrics(f, &self.choices),
            2 => self.controls.panel(f, &self.choices),
            else => self.controls.general(f, &self.choices),
        }
    }

    fn pageSwitch(self: *Window, f: Frame) void {
        _ = f.c.open(.{ .direction = .row, .align_items = .center, .justify = .center, .width = .fill, .height = .{ .px = theme.page_switch }, .background = f.colors.title_bar }, null);
        defer f.c.end();
        _ = segments.pageSwitch(f, &self.page, f.string(.settings));
    }
};
