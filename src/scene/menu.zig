//! The menu of the right button: what it shows, what is highlighted, and what a press, a
//! release or a key on it asks for.

const std = @import("std");
const types = @import("types");
const menu = @import("menu");
const overlay = @import("overlay");
const paint = @import("paint");

const items = std.enums.values(menu.Item);
/// How far the pointer goes, in logical pixels, before letting go of the button that opened the
/// menu chooses. A menu moved to fit the screen may have come up with an entry under it.
const slide_min = 4;

/// What its picture depends on.
const Look = struct { state: menu.State, dark: bool, hot: ?usize, scale: u32 };

pub const Menu = struct {
    open: bool = false,
    state: menu.State = .{ .language = .en },
    dark: bool = true,
    size: types.Size = .{ .width = 0, .height = 0 },
    /// The highlighted item: the pointer's, or the one the keys have come to.
    at: ?usize = null,
    /// The item under the pointer, which letting go of a button is for.
    under: ?usize = null,
    /// What number `follow` had last.
    of: ?u64 = null,
    /// It has had another since the button went down: another song, or other lyrics.
    outdated: bool = false,
    /// Where the press that opened it was.
    start: ?overlay.Point = null,
    /// What letting go of a button does: nothing while the one that opened the menu has not
    /// moved, nor when none went down on it.
    release: enum { opening, nothing, chooses } = .opening,
    /// What is on the screen.
    shown: ?Look = null,

    /// What an event asks for. `close` is to close it, with nothing chosen.
    pub const Answer = union(enum) { close, choose: menu.Choice };

    pub const Outline = struct { size: types.Size, card: overlay.Rect };

    /// Starts over, and returns the surface it takes and where on it the menu itself is.
    pub fn begin(self: *Menu, state: menu.State, dark: bool) Outline {
        var rows: Rows = undefined;
        const painted = paintedFor(state, &rows);
        self.* = .{ .open = true, .state = state, .dark = dark, .size = painted.size() };
        const place = painted.place(self.size);
        return .{ .size = place.surface, .card = .{ .x = @intCast(place.x), .y = @intCast(place.y), .width = self.size.width, .height = self.size.height } };
    }

    /// Follows the program, where `number` changes with the song and its lyrics. False when the menu would have another size, which it cannot
    /// take while it is open.
    pub fn follow(self: *Menu, state: menu.State, number: u64, dark: bool) bool {
        self.dark = dark;
        if (self.of) |of| self.outdated = self.outdated or of != number;
        self.of = number;
        const language = self.state.language;
        self.state = state;
        // Only the words of another language change its size while it is open.
        if (language == state.language) return true;
        var rows: Rows = undefined;
        return std.meta.eql(self.size, paintedFor(state, &rows).size());
    }

    pub fn take(self: *Menu, event: overlay.PopupEvent) ?Answer {
        // It may have been closed since.
        if (!self.open) return null;
        switch (event) {
            .pointer => |at| self.pointTo(at),
            .left => {
                self.at = null;
                self.under = null;
            },
            .button => |button| {
                if (button.pressed) {
                    if (button.code == overlay.right_button) return .close;
                    self.release = if (button.code == overlay.left_button) .chooses else .nothing;
                    self.outdated = false;
                    return null;
                }
                defer self.release = .nothing;
                const index = self.under orelse return null;
                // What cannot be chosen with nothing playing is about the song.
                if (self.release != .chooses or self.outdated and !items[index].enabled(.{ .language = .en, .several_screens = true })) return null;
                return self.choice(index);
            },
            .key => |key| switch (key) {
                .escape => return .close,
                .enter => return self.choice(self.at),
                .down => self.step(self.at, 1),
                .up => self.step(self.at, items.len - 1),
                .home => self.step(null, 1),
                .end => self.step(null, items.len - 1),
            },
            .placed => |at| self.start = at,
            .wheel => {},
            .closed => self.open = false,
        }
        return null;
    }

    fn pointTo(self: *Menu, at: overlay.Point) void {
        if (self.release == .opening) if (self.start) |start| if (std.math.hypot(at.x - start.x, at.y - start.y) >= slide_min) {
            self.release = .chooses;
        };
        var rows: Rows = undefined;
        const painted = paintedFor(self.state, &rows);
        self.under = for (items, 0..) |item, index| {
            if (item.label(self.state) == null) continue;
            const box = painted.rowBox(index, self.size.width);
            if (at.x >= box.x and at.x < box.x + box.width and at.y >= box.y and at.y < box.y + box.height) break index;
        } else null;
        self.at = self.under;
    }

    /// To the next item that can be chosen, `by` items further each time and around the end.
    fn step(self: *Menu, from: ?usize, by: usize) void {
        // From before the first, or after the last.
        var index = from orelse if (by == 1) items.len - 1 else 0;
        for (items) |_| {
            index = (index + by) % items.len;
            if (items[index].choice(self.state) != null) break;
        }
        self.at = index;
    }

    fn choice(self: *const Menu, index: ?usize) ?Answer {
        return .{ .choose = items[index orelse return null].choice(self.state) orelse return null };
    }

    /// The highlighted item: none that cannot be chosen.
    fn hot(self: *const Menu) ?usize {
        const index = self.at orelse return null;
        return if (items[index].choice(self.state) != null) index else null;
    }

    fn look(self: *const Menu, scale: u32) Look {
        return .{ .state = self.state, .dark = self.dark, .hot = self.hot(), .scale = scale };
    }

    /// Whether at `scale` it looks other than it does on the screen.
    pub fn stale(self: *const Menu, scale: u32) bool {
        return !std.meta.eql(self.shown, self.look(scale));
    }

    pub fn presented(self: *Menu, scale: u32) void {
        self.shown = self.look(scale);
    }

    pub fn draw(self: *const Menu, canvas: types.Canvas) void {
        var rows: Rows = undefined;
        paintedFor(self.state, &rows).draw(canvas, self.size, self.hot(), self.dark);
    }
};

const Rows = [items.len]paint.Menu.Row;

fn paintedFor(state: menu.State, rows: *Rows) paint.Menu {
    for (rows, items) |*row, item| {
        row.* = if (item.label(state)) |label| .{ .entry = .{ .label = label, .enabled = item.enabled(state) } } else .rule;
    }
    return .{ .rows = rows, .language = state.language.tag() };
}
