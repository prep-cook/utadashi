//! The control that shows a font and opens the list of the others, with a field that narrows it down.

const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const popup = @import("popup.zig");
const select = @import("select.zig");
const scroll = @import("scroll.zig");
const frame = @import("frame.zig");
const families_file = @import("installed.zig");
const strings = @import("strings.zig");
const types = @import("types");
const FontName = @import("preferences").FontName;
const Field = @import("field.zig").Field;
const Frame = frame.Frame;

const pad = theme.s1;
pub const list_width = theme.font_list + 2 * pad;
pub const list_height = theme.control_height + theme.small_control * theme.font_rows + 2 * pad + pad;

const latin = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";

/// The letters a font in the list has, by the language of the interface.
pub fn letters(language: strings.Language) []const u8 {
    return switch (language) {
        .en => latin,
        // Those of the preview's translation: a font for Chinese need not have Japanese ones.
        .zh_tw, .zh_cn => strings.get(language, .sample_translation),
    };
}

/// What fontconfig answers with the font for interfaces.
const system_font = (types.Style{}).font;

pub const FontSelect = struct {
    open: bool = false,
    list: FontList = .{},
    /// Those with the letters of the interface's language, read when the list opens for the
    /// first time: with many fonts it would hold up the window.
    families: ?[]const []const u8 = null,
    /// The language they were read for; null for ones that were given.
    read_for: ?strings.Language = null,
    arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator),

    pub fn deinit(self: *FontSelect) void {
        self.list.search.deinit();
        self.arena.deinit();
    }

    /// The font that was picked instead of `chosen`.
    pub fn show(self: *FontSelect, f: Frame, chosen: FontName, options: select.Options) ?FontName {
        // What follows on the page keeps its identity when the popup comes and goes.
        _ = f.c.open(.{}, null);
        defer f.c.end();
        const is_system = std.mem.eql(u8, chosen.slice(), system_font);
        const shown = f.c.print("{s}", .{if (is_system) f.string(.system_font) else chosen.slice()});
        const it = select.opener(f, shown, options);
        if (!self.open) {
            if (it.clicked or f.key(it) == .down) {
                f.takeKey();
                self.open = true;
                self.list.start();
            }
            return null;
        }
        const outside = popup.clickedOutside(f);
        popup.open(f, .{ .box = it.rect, .left = it.rect.x - pad }, list_width, list_height);
        defer f.c.end();
        // One that is not installed is still the one that is set, and stands at the end.
        const all = std.mem.concat(f.c.alloc(), []const u8, &.{ &.{f.string(.system_font)}, self.installed(f.language), &.{shown} }) catch return null;
        const before = for (all, 0..) |name, i| {
            if (std.mem.eql(u8, name, shown)) break i;
        } else unreachable;
        const names = all[0..@max(all.len - 1, before + 1)];
        // Escape and Tab leave the field, and what is outside it closes the list.
        const picked = self.list.show(f, names, before);
        if (picked != null or outside or !self.list.focused) {
            self.open = false;
            // Tab has given the keyboard to another control, which keeps it.
            if (picked != null or outside or f.c.focus == 0) f.c.focusId(it.id);
            f.c.changed = true;
        }
        const index = picked orelse return null;
        if (index == before) return null;
        // The families were checked when they were read.
        return FontName.from(if (index == 0) system_font else names[index]) catch unreachable;
    }

    fn installed(self: *FontSelect, language: strings.Language) []const []const u8 {
        if (self.read_for) |read| if (read != language) {
            _ = self.arena.reset(.free_all);
            self.families = null;
        };
        if (self.families) |read| return read;
        self.read_for = language;
        self.families = families_file.families(self.arena.allocator(), letters(language)) catch |err| none: {
            std.log.warn("the fonts were not read: {t}", .{err});
            break :none &.{};
        };
        return self.families.?;
    }
};

/// What an open popup holds.
pub const FontList = struct {
    search: Field = .{},
    /// The row that Enter takes, among those that match.
    marked: usize = 0,
    /// The choice that the mark has followed: another one from outside takes the mark with it.
    seen: ?usize = null,
    focused: bool = false,
    /// Moves the list to the marked row.
    reveal: bool = true,

    fn start(self: *FontList) void {
        self.search.set("");
        self.search.buffer.focus();
        self.* = .{ .search = self.search };
    }

    /// The font that was picked.
    pub fn show(self: *FontList, f: Frame, names: []const []const u8, chosen: usize) ?usize {
        _ = f.c.open(.{ .padding = .all(pad), .gap = pad, .width = .fill, .height = .fill }, null);
        defer f.c.end();
        self.keys(f);
        const event = self.search.show(f, .{ .icon = .search, .name = f.string(.search_fonts), .width = theme.font_list });
        self.focused = self.search.focused;
        if (event.changed) {
            self.marked = 0;
            self.reveal = true;
        }
        const matching = self.matches(f.c.alloc(), names) catch return null;
        if (chosen != self.seen) if (std.mem.indexOfScalar(usize, matching, chosen)) |at| {
            self.* = .{ .search = self.search, .marked = at, .seen = chosen, .focused = self.focused };
        };
        self.marked = @min(self.marked, matching.len -| 1);
        var picked: ?usize = if (event.submitted and matching.len > 0) matching[self.marked] else null;

        const index = f.c.open(.{ .width = .fill, .height = .{ .px = theme.small_control * theme.font_rows }, .scroll = true, .scrollbar = .{ .overlay = f.colors.track_off } }, null);
        defer f.c.end();
        f.c.addA11y(index, .listbox, f.string(.font), "", false, true);
        if (self.reveal) scroll.reveal(f, index, self.marked, theme.small_control, theme.font_rows);
        self.reveal = false;
        for (matching, 0..) |name, row| {
            ui.keyInt(f.c, name);
            const it = select.option(f, names[name], theme.font_list, theme.small_control, row == self.marked, name == chosen);
            if (it.hovered) self.marked = row;
            if (it.clicked) picked = name;
        }
        return picked;
    }

    /// The arrows walk the list while the field has the keyboard, unless an input method is choosing with them.
    fn keys(self: *FontList, f: Frame) void {
        if (!self.focused or self.search.composing) return;
        switch (f.c.input.key orelse return) {
            .up => self.marked -|= 1,
            .down => self.marked += 1,
            else => return,
        }
        self.reveal = true;
        f.takeKey();
    }

    fn matches(self: *const FontList, arena: std.mem.Allocator, names: []const []const u8) ![]const usize {
        var found: std.ArrayList(usize) = .empty;
        const wanted = std.mem.trim(u8, self.search.text(), " ");
        for (names, 0..) |name, i| {
            if (std.ascii.findIgnoreCase(name, wanted) != null) try found.append(arena, i);
        }
        return found.items;
    }
};

test "the list has the fonts for the letters of the interface's language, also after it changes" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var select_: FontSelect = .{};
    defer select_.arena.deinit();
    for ([_]strings.Language{ .en, .zh_tw, .en, .zh_cn }) |language| {
        const wanted = try families_file.families(arena, if (language == .en) "Az" else strings.get(language, .sample_translation));
        try std.testing.expectEqualDeep(wanted, select_.installed(language));
    }
}
