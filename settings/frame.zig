//! What every component draws with: the frame being built, its colours and its language, and
//! the parts that components share.

const std = @import("std");
const ui = @import("nanoui").ui;
const icons = @import("icons.zig");
const strings = @import("strings.zig");
const theme = @import("theme.zig");

/// How a component shows itself. The catalogue holds the middle three still; pages use the others.
pub const State = enum { live, hover, pressed, focus, disabled };

/// What a control was found to be in this frame.
pub const Look = struct {
    id: u64,
    hovered: bool = false,
    pressed: bool = false,
    /// It has the keyboard, and the keyboard was used last.
    ringed: bool = false,
    focused: bool = false,
    clicked: bool = false,
    double_clicked: bool = false,
    /// Where it was in the last frame.
    rect: ui.Rect = .{},
};

pub const Key = std.meta.Child(@FieldType(@FieldType(ui.Context, "input"), "key"));

pub const TextOptions = struct {
    type: theme.Type = theme.body,
    color: ?ui.Color = null,
    dim: bool = false,
    medium: bool = false,
    /// A line that is longer ends in an ellipsis.
    width: ?f32 = null,
    alignment: ui.TextAlign = .start,
};

pub const Frame = struct {
    c: *ui.Context,
    colors: *const theme.Palette,
    language: strings.Language,

    pub fn init(c: *ui.Context, language: strings.Language) Frame {
        const colors = if (c.theme.dark) &theme.dark else &theme.light;
        c.pixel_snap = true;
        c.hand_cursor = false;
        c.keyboard_hides_hover = true;
        c.theme.background = colors.window;
        // nanoui draws its scroll bars in this colour.
        c.theme.muted = colors.text_dim;
        return .{ .c = c, .colors = colors, .language = language };
    }

    pub fn string(f: Frame, name: strings.Key) []const u8 {
        return strings.get(f.language, name);
    }

    /// A text that has a number in it.
    pub fn counted(f: Frame, name: strings.Key, number: usize) []const u8 {
        const before, const after = std.mem.cut(u8, f.string(name), "{d}").?;
        return f.c.print("{s}{d}{s}", .{ before, number, after });
    }

    /// One line of text in a box of its type's line, the baseline at its type's place.
    pub fn text(f: Frame, str: []const u8, options: TextOptions) void {
        const line: ui.Style = .{
            .direction = .row,
            .justify = switch (options.alignment) {
                .start => .start,
                .center => .center,
                .end => .end,
            },
            .width = if (options.width) |width| .{ .px = width } else .auto,
            .height = .{ .px = options.type.line },
        };
        _ = f.c.open(line, null);
        defer f.c.end();
        var style = f.textStyle(options);
        style.truncate = if (options.width != null) .ellipsis else .none;
        f.leaf(str, style, options);
    }

    /// Text that takes the width of its column and as many lines as it needs.
    pub fn wrapped(f: Frame, str: []const u8, options: TextOptions) void {
        var style = f.textStyle(options);
        style.wrap = true;
        style.text_align = options.alignment;
        f.leaf(str, style, options);
    }

    fn leaf(f: Frame, str: []const u8, style: ui.TextStyle, options: TextOptions) void {
        const color = options.color orelse if (options.dim) f.colors.text_dim else f.colors.text;
        const own = f.c.alloc().dupe(u8, str) catch str;
        _ = f.c.leaf(.{
            .offset = .{ .y = f.baselineShift(options.type, style) },
            .max_width = options.width orelse std.math.inf(f32),
        }, .{ .text = .{ .str = own, .style = style, .color = color } }, null);
    }

    /// How far nanoui, which centres the font's line, is from the baseline that the type fixes.
    pub fn baselineShift(f: Frame, kind: theme.Type, style: ui.TextStyle) f32 {
        const font = f.c.text.font(style);
        return kind.base - ((kind.line - font.lineHeight()) / 2 + font.leading / 2 + font.ascent);
    }

    fn textStyle(f: Frame, options: TextOptions) ui.TextStyle {
        return .{
            .family = theme.fonts(f.language),
            .stretch = theme.font_stretch,
            .size = options.type.size,
            .line_height = options.type.line,
            .weight = if (options.medium) .medium else .regular,
            .tabular = true,
        };
    }

    pub fn textWidth(f: Frame, str: []const u8, options: TextOptions) f32 {
        return ui.measureText(f.c, str, f.textStyle(options), null).w;
    }

    pub fn icon(f: Frame, name: icons.Name, color: ui.Color) void {
        ui.icon(f.c, icons.small(name), .{ .size = theme.icon * theme.icon_scale, .frame = theme.icon, .color = color });
    }

    /// Opens the box of a control that takes the pointer, and with `focusable` the keyboard. `Context.end` closes it.
    pub fn control(f: Frame, style: ui.Style, state: State, focusable: bool) Look {
        var own = style;
        own.control = true;
        if (state == .disabled) own.opacity = theme.disabled;
        const index = f.c.open(own, null);
        return f.look(index, state, focusable);
    }

    pub fn look(f: Frame, index: u32, state: State, focusable: bool) Look {
        const id = f.c.node(index).id;
        if (state != .live) return .{ .id = id, .hovered = state == .hover, .pressed = state == .pressed, .ringed = state == .focus };
        const focus = f.c.focus;
        const it = f.c.interact(index, .{ .focusable = focusable });
        // A press on a part that the keyboard does not reach leaves the focus where it is.
        if (!focusable) f.c.focus = focus;
        return .{
            .id = id,
            .hovered = it.hovered,
            .pressed = it.pressed,
            .ringed = it.focus_visible,
            .focused = it.focused,
            .clicked = it.clicked,
            .double_clicked = it.double_clicked,
            .rect = it.rect orelse .{},
        };
    }

    /// The colour of a control on its way between the three.
    pub fn tint(f: Frame, it: Look, normal: ui.Color, hover: ui.Color, down: ui.Color) ui.Color {
        const over = f.c.animate(it.id, 0, if (it.hovered) 1 else 0, theme.pace);
        const held = f.c.animate(it.id, 1, if (it.pressed) 1 else 0, theme.pace);
        return normal.mix(hover, over).mix(down, held);
    }

    /// The raised face of buttons and of controls that open a popup, for the open box.
    pub fn face(f: Frame, it: Look) void {
        const fill = f.tint(it, f.colors.control, f.colors.control_hover, f.colors.control_down);
        f.surface(theme.radius, fill, f.colors.control_edge, f.raised());
    }

    /// The small shadow of what stands a little above the page.
    pub fn raised(f: Frame) ui.Shadow {
        return .{ .color = f.colors.shadow, .blur = theme.shadow_blur, .y = theme.shadow_drop, .spread = theme.shadow_spread };
    }

    /// Paints the open box, whose size is fixed. The fill ends where the edge begins, so the
    /// edge is seen on what is behind the box; a border of nanoui would lie on the fill.
    pub fn surface(f: Frame, radius: f32, fill: ui.Color, edge: ui.Color, shadow: ?ui.Shadow) void {
        const line = theme.hairline;
        _ = f.c.leaf(f.around(0, .{ .radius = radius, .corner_circular = true, .border = edge, .shadow = shadow }), .none, null);
        _ = f.c.leaf(f.around(-line, .{ .radius = radius - line, .corner_circular = true, .background = fill }), .none, null);
    }

    /// The focus of the open box, whose size is fixed, `gap` outside its edge.
    pub fn ring(f: Frame, radius: f32, gap: f32) void {
        const out = gap + theme.focus_width;
        _ = f.c.leaf(f.around(out, .{ .radius = radius + out, .corner_circular = true, .border = f.colors.accent, .border_width = theme.focus_width }), .none, null);
    }

    /// `style`, placed `out` outside the open box on every side.
    fn around(f: Frame, out: f32, style: ui.Style) ui.Style {
        const box = f.current();
        var own = style;
        own.absolute = true;
        own.offset = .{ .x = -box.padding.left - out, .y = -box.padding.top - out };
        own.width = .{ .px = box.width.px + 2 * out };
        own.height = .{ .px = box.height.px + 2 * out };
        return own;
    }

    /// The style of the innermost open box.
    pub fn current(f: Frame) *ui.Style {
        return &f.c.node(f.openIndex()).style;
    }

    pub fn openIndex(f: Frame) u32 {
        return f.c.stack.items[f.c.stack.items.len - 1];
    }

    /// The key of this frame, for a control that has the keyboard. `takeKey` when it is used.
    pub fn key(f: Frame, it: Look) ?Key {
        return if (it.focused) f.c.input.key else null;
    }

    pub fn takeKey(f: Frame) void {
        f.c.input.key = null;
        f.c.changed = true;
    }
};
