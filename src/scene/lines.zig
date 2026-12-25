//! The list of the song's lines, opened to say which one is being sung: what it shows and
//! scrolls to, and what a press or a key on it asks for.

const std = @import("std");
const types = @import("types");
const text = @import("text");
const overlay = @import("overlay");
const paint = @import("paint");

/// How many rows one notch of the wheel goes by.
const wheel_rows = 3;
/// How long after it is first drawn a press is not taken for a choice: the second press
/// of a double click on the entry that opened it may come down on a row.
pub const settle_ms = 400;

/// What its picture depends on.
const Look = struct { view: paint.Lines.View, dark: bool, scale: u32 };

pub const Lines = struct {
    pub const width = paint.Lines.width;

    open: bool = false,
    /// Holds `texts` and `lines`; null while there are none.
    arena: ?std.heap.ArenaAllocator = null,
    /// The rows: the text of every line that is not blank, and its place among the lines.
    texts: []const []const u8 = &.{},
    lines: []const usize = &.{},
    language: text.Language = .en,
    dark: bool = true,
    /// The number of the song and lyrics it lists, see `follow`.
    of: u64 = 0,
    /// The first row seen.
    top: usize = 0,
    /// The highlighted row.
    at: ?usize = null,
    /// Where the pointer is, while it is on the list.
    pointer: ?overlay.Point = null,
    /// The row of the line on the panel.
    now: ?usize = null,
    /// When it was first drawn.
    since: ?types.Ms = null,
    /// What is on the screen.
    shown: ?Look = null,

    /// What an event asks for: to close it with nothing chosen, or to start from a line.
    pub const Answer = union(enum) { close, choose: usize };

    pub const Outline = struct { size: types.Size, card: overlay.Rect };

    /// What the list is opened for.
    pub const Start = struct {
        lines: []const types.Line,
        /// The line on the panel, if it shows one.
        line: ?usize,
        /// How many have started. It opens around the last of them.
        started: usize,
        /// Changes with the song and its lyrics.
        number: u64,
        language: text.Language,
        dark: bool,
    };

    /// Starts over, with the last line that started in the middle row, and returns the surface it
    /// takes and where on it the list itself is. Null when no line has a text.
    pub fn begin(self: *Lines, gpa: std.mem.Allocator, start: Start) !?Outline {
        self.close();
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        var texts: std.ArrayList([]const u8) = .empty;
        var lines: std.ArrayList(usize) = .empty;
        for (start.lines, 0..) |line, index| {
            if (types.isBlank(line.text)) continue;
            try texts.append(arena.allocator(), try arena.allocator().dupe(u8, line.text));
            try lines.append(arena.allocator(), index);
        }
        if (lines.items.len == 0) {
            arena.deinit();
            return null;
        }
        self.* = .{ .open = true, .arena = arena, .texts = texts.items, .lines = lines.items, .language = start.language, .dark = start.dark, .of = start.number };
        self.now = self.rowOf(start.line);
        var before: usize = 0;
        while (before < self.lines.len and self.lines[before] < start.started) before += 1;
        self.top = @min((before -| 1) -| paint.Lines.shown / 2, self.lastTop());
        const list = self.picture();
        const card = list.size();
        const place = list.place(card);
        return .{ .size = place.surface, .card = .{ .x = @intCast(place.x), .y = @intCast(place.y), .width = card.width, .height = card.height } };
    }

    /// Ends the list and frees what it holds. Also ends one that is not there.
    pub fn close(self: *Lines) void {
        if (self.arena) |arena| arena.deinit();
        self.* = .{};
    }

    /// Follows the program: `line` is the one on the panel now. False when the list is out of
    /// date, being of another song, other lyrics or another language.
    pub fn follow(self: *Lines, number: u64, language: text.Language, dark: bool, line: ?usize) bool {
        if (number != self.of or language != self.language) return false;
        self.dark = dark;
        self.now = self.rowOf(line);
        return true;
    }

    /// Takes an event of its popup at `now`, by the monotonic clock.
    pub fn take(self: *Lines, event: overlay.PopupEvent, now: types.Ms) ?Answer {
        // It may have been closed since.
        if (!self.open) return null;
        switch (event) {
            .pointer => |at| {
                self.pointer = at;
                self.at = self.under();
            },
            .left => {
                self.pointer = null;
                self.at = null;
            },
            // A row is chosen as the button goes down: the time is what counts.
            .button => |button| {
                if (!button.pressed) return null;
                if (button.code == overlay.right_button) return .close;
                if (button.code != overlay.left_button) return null;
                if (now - (self.since orelse return null) < settle_ms) return null;
                return .{ .choose = self.lines[self.under() orelse return null] };
            },
            .key => |key| switch (key) {
                .escape => return .close,
                .enter => return .{ .choose = self.lines[self.at orelse return null] },
                .up => self.select(if (self.at) |at| at -| 1 else self.now orelse self.top),
                .down => self.select(if (self.at) |at| at + 1 else self.now orelse self.top),
                .home => self.select(0),
                .end => self.select(self.lines.len - 1),
            },
            .wheel => |steps| {
                const rows = @as(i64, steps) * wheel_rows;
                self.top = @intCast(std.math.clamp(@as(i64, @intCast(self.top)) - rows, 0, @as(i64, @intCast(self.lastTop()))));
                if (self.pointer != null) self.at = self.under();
            },
            .placed => {},
            .closed => self.close(),
        }
        return null;
    }

    /// Highlights `row`, or the last one, and scrolls until it is seen.
    fn select(self: *Lines, row: usize) void {
        const at = @min(row, self.lines.len - 1);
        self.at = at;
        self.top = std.math.clamp(self.top, (at + 1) -| paint.Lines.shown, at);
    }

    /// The row under the pointer.
    fn under(self: *const Lines) ?usize {
        const at = self.pointer orelse return null;
        const list = self.picture();
        for (0..list.seen()) |slot| {
            const box = list.rowBox(slot);
            if (at.x >= box.x and at.x < box.x + box.width and at.y >= box.y and at.y < box.y + box.height) return self.top + slot;
        }
        return null;
    }

    fn rowOf(self: *const Lines, line: ?usize) ?usize {
        return std.mem.findScalar(usize, self.lines, line orelse return null);
    }

    fn lastTop(self: *const Lines) usize {
        return self.lines.len -| paint.Lines.shown;
    }

    fn picture(self: *const Lines) paint.Lines {
        return .{ .rows = self.texts, .heading = text.get(self.language, .from_line_heading), .mark = text.get(self.language, .shown_now), .language = self.language.tag() };
    }

    fn look(self: *const Lines, scale: u32) Look {
        // A row out of sight does not change the picture.
        const now = if (self.now) |now| if (now >= self.top and now < self.top + paint.Lines.shown) now else null else null;
        return .{ .view = .{ .top = self.top, .hot = self.at, .now = now }, .dark = self.dark, .scale = scale };
    }

    /// Whether at `scale` it looks other than it does on the screen.
    pub fn stale(self: *const Lines, scale: u32) bool {
        return !std.meta.eql(self.shown, self.look(scale));
    }

    /// A picture at `scale` was shown at `now`.
    pub fn presented(self: *Lines, scale: u32, now: types.Ms) void {
        self.shown = self.look(scale);
        if (self.since == null) self.since = now;
    }

    pub fn draw(self: *const Lines, canvas: types.Canvas) void {
        const list = self.picture();
        list.draw(canvas, list.size(), .{ .top = self.top, .hot = self.at, .now = self.now }, self.dark);
    }
};
