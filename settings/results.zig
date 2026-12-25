//! The search results: a header and the rows below it.

const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const scroll = @import("scroll.zig");
const frame = @import("frame.zig");
const Frame = frame.Frame;

pub const Result = struct {
    song: []const u8,
    /// The singer and the album.
    by: []const u8,
    source: []const u8,
    /// It has a time for each word, not only for each line.
    words: bool,
    length: []const u8,
    difference: []const u8,
    /// The lyrics that the panel shows now.
    current: bool = false,
};

/// Source, timing, length and difference.
const widths = [_]f32{ theme.source_column, theme.timing_column, theme.length_column, theme.difference_column };
pub const columns = @reduce(.Add, @as(@Vector(widths.len, f32), widths));

/// `activated`: Enter, or a double click, asks to use the selected result.
pub const Event = enum { none, changed, activated };

fn header(f: Frame, found: []const u8, width: f32) void {
    _ = f.c.open(.{ .direction = .row, .width = .{ .px = width }, .padding = .xy(theme.s3, 0) }, null);
    defer f.c.end();
    const style: frame.TextOptions = .{ .type = theme.small, .dim = true };
    var names = style;
    names.width = width - 2 * theme.s3 - columns;
    f.text(found, names);
    cells(f, .{ f.string(.source), f.string(.timing), f.string(.length), f.string(.difference) }, @splat(style));
}

/// The header, where `found` says how many there are, and the list below it: one stop for Tab; the
/// arrow keys choose. The rows scroll in `height`.
pub fn list(f: Frame, found: []const u8, results: []const Result, selected: *usize, width: f32, height: f32) Event {
    _ = f.c.open(.{ .gap = theme.s2 }, null);
    defer f.c.end();
    header(f, found, width);
    const before = selected.*;
    // The focus of a row lies on its edge, so the list may cut what is outside it.
    const it = f.control(.{ .width = .{ .px = width }, .height = .{ .px = height }, .scroll = true }, .live, true);
    defer f.c.end();
    f.c.addA11y(f.openIndex(), .listbox, f.string(.results), "", false, true);
    if (f.key(it)) |key| if (stepped(before, results.len, key)) |next| {
        selected.* = next;
        scroll.reveal(f, f.openIndex(), next, theme.result_height, height / theme.result_height);
        f.takeKey();
    };
    // Not a pointer's click, which lands on a row: Enter, Space or a screen reader.
    var used = it.clicked and !f.c.input.released and before < results.len;
    for (results, 0..) |result, i| {
        const pointed = row(f, result, width, i == selected.*, it.ringed, .live);
        if (pointed.clicked) {
            selected.* = i;
            used = used or pointed.double_clicked;
            f.c.focusId(it.id);
            f.c.changed = true;
        }
    }
    return if (used) .activated else if (selected.* != before) .changed else .none;
}

fn stepped(at: usize, count: usize, key: frame.Key) ?usize {
    return switch (key) {
        .up => at -| 1,
        .down => @min(at + 1, count - 1),
        .home => 0,
        .end => count - 1,
        else => null,
    };
}

/// One result. `ringed`: the list has the keyboard, and shows it on the selected row.
pub fn row(f: Frame, result: Result, width: f32, selected: bool, ringed: bool, state: frame.State) frame.Look {
    const index = f.c.open(.{ .width = .{ .px = width }, .height = .{ .px = theme.result_height }, .radius = theme.radius, .corner_circular = true, .control = true }, null);
    defer f.c.end();
    const it = f.look(index, state, false);
    f.c.addA11y(index, .option, f.c.print("{s}, {s}, {s}", .{ result.song, result.by, result.source }), "", selected, true);
    const colors = f.colors;
    if (selected)
        f.surface(theme.radius, colors.accent_tint, colors.accent_edge, null)
    else if (it.pressed or it.hovered)
        f.current().background = if (it.pressed) colors.control_down else colors.row_hover;
    {
        _ = f.c.open(.{ .direction = .row, .align_items = .center, .width = .fill, .height = .fill, .padding = .xy(theme.s3, 0) }, null);
        defer f.c.end();
        const room = width - 2 * theme.s3 - columns;
        {
            _ = f.c.open(.{ .width = .{ .px = room } }, null);
            defer f.c.end();
            song(f, result, room - theme.s4, selected);
            f.text(result.by, .{ .type = theme.small, .dim = true, .width = room - theme.s4 });
        }
        const timing = f.string(if (result.words) .words else .lines);
        cells(f, .{ result.source, timing, result.length, result.difference }, .{ .{}, .{ .dim = !result.words }, .{}, .{ .dim = true } });
    }
    if (it.ringed or (ringed and selected)) f.ring(theme.radius, -theme.focus_width);
    return it;
}

/// The title, and beside it a mark on the lyrics in use, which stays whole when the title is long.
fn song(f: Frame, result: Result, room: f32, selected: bool) void {
    _ = f.c.open(.{ .direction = .row, .gap = theme.s2 }, null);
    defer f.c.end();
    const small: frame.TextOptions = .{ .type = theme.small, .color = f.colors.accent };
    const mark = f.string(.in_use);
    const taken = if (result.current) theme.s2 + theme.icon + theme.s1 + f.textWidth(mark, small) else 0;
    const natural = f.textWidth(result.song, .{ .medium = selected });
    f.text(result.song, .{ .medium = selected, .width = @min(natural, room - taken) });
    if (!result.current) return;
    _ = f.c.open(.{ .direction = .row, .gap = theme.s1 }, null);
    defer f.c.end();
    {
        _ = f.c.open(.{ .padding = .{ .top = (theme.body.line - theme.icon) / 2 } }, null);
        defer f.c.end();
        f.icon(.check, f.colors.accent);
    }
    _ = f.c.open(.{ .padding = .{ .top = theme.body.base - theme.small.base } }, null);
    defer f.c.end();
    f.text(mark, small);
}

/// The columns at the right, the same in the header and the rows.
fn cells(f: Frame, texts: [widths.len][]const u8, styles: [widths.len]frame.TextOptions) void {
    for (texts, styles, widths, 0..) |str, style, width, i| {
        var own = style;
        own.width = width;
        own.alignment = if (i == 0) .start else .center;
        f.text(str, own);
    }
}
