//! A text field with an icon in front and a button that clears it.

const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const button = @import("button.zig");
const Frame = @import("frame.zig").Frame;
const State = @import("frame.zig").State;

pub const Options = struct {
    icon: icons.Name,
    /// Stands in the empty field, and is what a screen reader says.
    name: []const u8,
    width: f32,
    state: State = .live,
    /// Maps or drops each character that is typed.
    filter: ?*const fn (u21) ?u21 = null,
};

pub const Event = struct {
    /// There is another text, and no composition is in progress.
    changed: bool = false,
    /// Enter was pressed, and not to end a composition.
    submitted: bool = false,
};

/// What the second field of a search line gets of its width. The first has `theme.song_field`, the
/// button "Search" its own, and `theme.s2` stands between the three.
pub fn singerWidth(f: Frame, line: f32) f32 {
    return line - theme.song_field - button.width(f, f.string(.search), .{ .icon = .search }) - 2 * theme.s2;
}

pub const Field = struct {
    buffer: ui.TextBuffer = .{},
    /// The last text that was really entered: never one that is only being composed.
    entered: ui.TextBuffer = .{},
    /// The hash of the text that the owner knows: `changed` tells of another.
    known: u64 = hash(""),
    composing: bool = false,
    focused: bool = false,
    /// The undo history is to be dropped, at the next frame: it is kept by the id of the frame.
    forgets: bool = false,

    pub fn deinit(self: *Field) void {
        self.buffer.deinit();
        self.entered.deinit();
    }

    pub fn text(self: *const Field) []const u8 {
        return self.entered.text();
    }

    /// Gives the field a text that its owner knows already.
    pub fn set(self: *Field, value: []const u8) void {
        self.buffer.set(value);
        self.entered.set(value);
        self.known = hash(value);
        self.composing = false;
    }

    /// Drops the undo history, for a field that gets the text of something else.
    pub fn forget(self: *Field) void {
        self.forgets = true;
    }

    pub fn show(self: *Field, f: Frame, options: Options) Event {
        const c = f.c;
        const width = options.width;
        const height = theme.control_height;
        const live = options.state == .live;
        const index = c.open(.{
            .width = .{ .px = width },
            .height = .{ .px = height },
            .opacity = if (options.state == .disabled) theme.disabled else 1,
        }, null);
        defer c.end();
        f.surface(theme.radius, f.colors.field, f.colors.control_edge, null);
        // The whole face takes a click, not only the line of text.
        if (live) {
            if (f.look(index, .live, false).clicked) self.buffer.focus();
        }
        {
            _ = c.open(.{ .absolute = true, .offset = .{ .x = theme.s2, .y = (height - theme.icon) / 2 } }, null);
            defer c.end();
            f.icon(options.icon, f.colors.text_dim);
        }
        const left = 2 * theme.s2 + theme.icon;
        const room = width - left - height;
        _ = c.open(.{ .absolute = true, .offset = .{ .x = left, .y = (height - theme.body.line) / 2 } }, null);
        if (!live) {
            if (self.text().len > 0) f.text(self.text(), .{ .width = room }) else f.text(options.name, .{ .width = room, .dim = true });
            c.end();
            if (options.state == .focus) self.clearButton(f, width);
            if (options.state == .focus) f.ring(theme.radius, -theme.hairline);
            return .{};
        }
        const id, const result = self.edit(f, room, options);
        c.end();
        self.focused = result.focused;
        if (result.focused) f.ring(theme.radius, -theme.hairline);
        const was_composing = self.composing;
        self.follow(c, id);
        if (result.focused and self.buffer.text().len > 0) self.clearButton(f, width);

        const now = hash(self.text());
        const changed = !self.composing and now != self.known;
        if (changed) self.known = now;
        return .{ .changed = changed, .submitted = result.submitted and !was_composing and !self.composing };
    }

    /// Takes what was entered from what the editor did with the field in this frame. A composition that
    /// ends without a commit, cancelled or left by the focus or a click, is taken out of the field again.
    fn follow(self: *Field, c: *ui.Context, id: u64) void {
        const marked = if (c.edits.getPtr(id)) |editing| editing.marked else null;
        const committed = for (c.input.opsFor(id)) |op| {
            if (op == .insert or op == .unmark) break true;
        } else false;
        const all = self.buffer.text();
        // A part may be committed while the rest is still composed.
        if (committed or (marked == null and !self.composing)) {
            const range = marked orelse .{ 0, 0 };
            self.entered.set(all[0..range[0]]);
            _ = self.entered.insert(range[0], all[range[1]..]);
        } else if (marked == null and !std.mem.eql(u8, all, self.text())) {
            self.buffer.set(self.text());
            c.changed = true;
        }
        self.composing = marked != null;
    }

    fn edit(self: *Field, f: Frame, room: f32, options: Options) struct { u64, ui.TextFieldResult } {
        _ = f.c.open(.{ .offset = .{ .y = f.baselineShift(theme.body, .{ .size = theme.body.size }) - theme.bare_field } }, null);
        defer f.c.end();
        const id = f.c.peekId(null);
        if (self.forgets) {
            if (f.c.edits.getPtr(id)) |editing| editing.undo.deinit(f.c.gpa);
            self.forgets = false;
        }
        const result = ui.textField(f.c, &self.buffer, .{
            .placeholder = options.name,
            .label = options.name,
            .width = .{ .px = room },
            .size = theme.body.size,
            .line_height = theme.body.line,
            .bare = true,
            .color = f.colors.text,
            .placeholder_color = f.colors.text_dim,
            .selection_color = f.colors.accent_tint,
            .caret_color = f.colors.text,
            .caret = .{ .width = theme.caret, .radius = 0 },
            .filter = options.filter,
        });
        return .{ id, result };
    }

    fn clearButton(self: *Field, f: Frame, width: f32) void {
        const c = f.c;
        _ = c.open(.{ .absolute = true, .offset = .{ .x = width - theme.small_control - theme.knob_inset, .y = theme.knob_inset } }, null);
        defer c.end();
        if (button.clearer(f, f.string(.clear))) {
            // Not `set`: the owner is still to be told.
            self.buffer.clear();
            self.entered.clear();
            self.composing = false;
            c.changed = true;
        }
    }
};

fn hash(value: []const u8) u64 {
    return std.hash.Wyhash.hash(0, value);
}
