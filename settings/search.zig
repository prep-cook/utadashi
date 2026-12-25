//! The search window: the song, what to search for, what was found, and its first lines.

const std = @import("std");
const link = @import("link");
const types = @import("types");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const strings = @import("strings.zig");
const results = @import("results.zig");
const message = @import("message.zig");
const button = @import("button.zig");
const fields = @import("field.zig");
const connection = @import("connection.zig");
const Cover = @import("cover.zig").Cover;
const frame = @import("frame.zig");
const Frame = frame.Frame;

pub const Search = struct {
    gpa: std.mem.Allocator,
    link: *connection.Connection,
    /// The last `song`. Null until the program has told it.
    told: ?connection.Message = null,
    title: fields.Field = .{},
    artist: fields.Field = .{},
    cover: Cover,
    /// The number of the last search. It goes on when the window is opened again.
    number: u32 = 0,
    /// The `results` of that search, which `found` borrows from.
    answers: std.ArrayList(connection.Message) = .empty,
    found: std.ArrayList(link.Result) = .empty,
    /// Null while it goes on. Then whether a source could not be asked.
    incomplete: ?bool = null,
    selected: usize = 0,
    /// The last `in_use`.
    in_use: ?connection.Message = null,
    /// A decision was sent and has no answer yet.
    waiting: bool = false,
    /// What came of the last decision, told beside the buttons.
    notice: ?strings.Key = null,
    /// The song that a file is being chosen for.
    file_for: ?u32 = null,

    pub fn init(gpa: std.mem.Allocator, program: *connection.Connection, cover: Cover) Search {
        return .{ .gpa = gpa, .link = program, .cover = cover };
    }

    pub fn deinit(self: *Search) void {
        self.dropFound();
        self.answers.deinit(self.gpa);
        self.found.deinit(self.gpa);
        self.title.deinit();
        self.artist.deinit();
        self.cover.deinit();
        for ([_]?connection.Message{ self.told, self.in_use }) |kept| if (kept) |held| held.deinit();
    }

    /// Forgets the song of a window that is closed. The next one told is new to it.
    pub fn reset(self: *Search) void {
        if (self.told) |told| told.deinit();
        self.told = null;
        self.file_for = null;
    }

    fn dropFound(self: *Search) void {
        for (self.answers.items) |answer| answer.deinit();
        self.answers.clearRetainingCapacity();
        self.found.clearRetainingCapacity();
    }

    fn song(self: *const Search) ?@FieldType(link.ToWindow, "song") {
        return if (self.told) |told| told.value.song else null;
    }

    fn isFor(self: *const Search, number: u32) bool {
        return if (self.song()) |current| current.number == number else false;
    }

    /// Takes over what the program has told this window.
    pub fn take(self: *Search, told: connection.Message) !void {
        var kept = false;
        defer if (!kept) told.deinit();
        switch (told.value) {
            .song => {
                try self.cover.set(told.value.song.cover, told.value.song.number);
                kept = true;
                self.introduce(told);
            },
            .results => |answer| {
                if (!self.isFor(answer.song) or answer.search != self.number) return;
                try self.found.ensureUnusedCapacity(self.gpa, answer.songs.len);
                try self.answers.append(self.gpa, told);
                kept = true;
                self.found.appendSliceAssumeCapacity(answer.songs);
            },
            .searched => |end| if (self.isFor(end.song) and end.search == self.number) {
                self.incomplete = end.incomplete;
            },
            .in_use => {
                if (self.in_use) |old| old.deinit();
                self.in_use = told;
                kept = true;
            },
            .chosen => |answer| self.answered(answer.song, .saved),
            .not_saved => |answer| self.answered(answer.song, .not_saved),
            .file_refused => |file| self.answered(file.song, switch (file.reason) {
                inline else => |reason| @field(strings.Key, @tagName(reason)),
            }),
            // These are for both windows.
            .state, .show, .busy => {},
        }
    }

    /// Takes over a `song`: more about the same one, or another one, which is searched for.
    fn introduce(self: *Search, told: connection.Message) void {
        const same = self.isFor(told.value.song.number);
        if (self.told) |old| old.deinit();
        self.told = told;
        if (same) return;
        self.waiting = false;
        const track = told.value.song.track orelse return;
        // Undo must not bring back what was typed for another song.
        self.title.forget();
        self.artist.forget();
        self.title.set(track.title);
        self.artist.set(track.artist);
        self.search();
    }

    fn answered(self: *Search, number: u32, notice: strings.Key) void {
        if (!self.isFor(number)) return;
        self.waiting = false;
        self.notice = notice;
    }

    fn search(self: *Search) void {
        self.dropFound();
        self.number += 1;
        self.selected = 0;
        self.incomplete = null;
        self.notice = null;
        self.link.send(.{ .search = .{ .song = self.song().?.number, .number = self.number, .title = self.title.text(), .artist = self.artist.text() } });
    }

    fn decide(self: *Search, decision: link.ToProgram) void {
        self.notice = null;
        self.waiting = true;
        self.link.send(decision);
    }

    fn choose(self: *Search) void {
        if (self.waiting or self.found.items.len == 0) return;
        self.decide(.{ .choose = .{ .song = self.song().?.number, .lyrics = self.found.items[self.selected].song } });
    }

    /// The answer of the file dialog, which was opened for the song of that moment.
    pub fn takeFile(self: *Search, path: []const u8) void {
        const number = self.file_for orelse return;
        if (!self.isFor(number)) return;
        // Such a name cannot be told to the program.
        if (!std.unicode.utf8ValidateSlice(path)) self.notice = .unreadable else self.decide(.{ .choose_file = .{ .song = number, .path = path } });
    }

    /// What is below the title bar. Whether a file is to be chosen, for `takeFile`.
    pub fn show(self: *Search, f: Frame) bool {
        const current = self.song() orelse return false;
        const track = current.track orelse {
            _ = message.centered(f, .nothing_plays);
            return false;
        };
        const width = f.c.size.w - 2 * theme.box_margin;
        {
            _ = f.c.open(.{ .padding = .{ .left = theme.box_margin, .top = theme.s5 }, .gap = theme.s4 }, null);
            defer f.c.end();
            self.head(f, track, width);
            self.query(f, width);
        }
        if (self.found.items.len > 0)
            self.list(f, track, width)
        else if (message.centered(f, if (self.incomplete) |incomplete| if (incomplete) .offline else .not_found else .searching))
            self.search();
        return self.lower(f, width, current.number);
    }

    fn head(self: *const Search, f: Frame, track: types.Track, width: f32) void {
        _ = f.c.open(.{ .direction = .row, .align_items = .center, .gap = theme.s4 }, null);
        defer f.c.end();
        self.cover.show(f);
        _ = f.c.open(.{}, null);
        defer f.c.end();
        const room = width - theme.cover - theme.s4;
        f.text(track.title, .{ .type = theme.title, .medium = true, .width = room });
        f.text(joined(f, &.{ track.artist, track.album, length(f, track.duration) }), .{ .dim = true, .width = room });
    }

    fn query(self: *Search, f: Frame, width: f32) void {
        _ = f.c.open(.{ .direction = .row, .gap = theme.s2 }, null);
        defer f.c.end();
        const by_title = self.title.show(f, .{ .icon = .song, .name = f.string(.song), .width = theme.song_field });
        const by_artist = self.artist.show(f, .{ .icon = .person, .name = f.string(.artist), .width = fields.singerWidth(f, width) });
        const searching = self.found.items.len == 0 and self.incomplete == null;
        const pressed = button.button(f, f.string(.search), .{ .icon = .search, .state = if (searching) .disabled else .live });
        if (by_title.changed or by_artist.changed) self.notice = null;
        if (by_title.submitted or by_artist.submitted or pressed) self.search();
    }

    fn list(self: *Search, f: Frame, track: types.Track, width: f32) void {
        const rows = f.c.alloc().alloc(results.Result, self.found.items.len) catch @panic("OOM");
        for (rows, self.found.items) |*row, result| row.* = .{
            .song = result.title,
            .by = joined(f, &.{ result.artist, result.album }),
            .source = switch (result.song.provider) {
                .local => "",
                inline else => |source| f.string(@field(strings.Key, @tagName(source))),
            },
            .words = result.timing == .word,
            .length = length(f, result.duration),
            .difference = difference(f, result.duration, track.duration),
            .current = if (self.in_use) |told| sameSong(told.value.in_use, result.song) else result.in_use,
        };
        const found = f.counted(if (self.incomplete orelse false) .some_found else .results_found, rows.len);
        const height = f.c.size.h - theme.results_top - theme.s4 - theme.lower_height;
        _ = f.c.open(.{ .padding = .xy(theme.box_margin, theme.s4) }, null);
        defer f.c.end();
        // Another search begins at the top of its list.
        ui.keyInt(f.c, self.number);
        switch (results.list(f, found, rows, &self.selected, width, height)) {
            .none => {},
            .changed => self.notice = null,
            .activated => self.choose(),
        }
    }

    fn lower(self: *Search, f: Frame, width: f32, number: u32) bool {
        _ = f.c.open(.{ .width = .fill, .height = .{ .px = theme.lower_height }, .padding = .{ .left = theme.box_margin, .top = theme.s4, .bottom = theme.s5 }, .justify = .space_between, .background = f.colors.side }, null);
        defer f.c.end();
        _ = f.c.open(.{ .padding = .{ .left = theme.s3 }, .gap = theme.s2 }, null);
        if (self.found.items.len > 0) firstLines(f, self.found.items[self.selected], width - 2 * theme.s3);
        f.c.end();

        _ = f.c.open(.{ .direction = .row, .align_items = .center, .gap = theme.s2, .width = .{ .px = width } }, null);
        defer f.c.end();
        const state: frame.State = if (self.waiting) .disabled else .live;
        const wants_file = button.button(f, f.string(.choose_file), .{ .icon = .file, .state = state });
        if (wants_file) {
            self.notice = null;
            self.file_for = number;
        }
        if (button.button(f, f.string(.no_lyrics), .{ .icon = .no_lyrics, .state = state })) self.decide(.{ .no_lyrics = .{ .song = number } });
        {
            _ = f.c.open(.{ .grow = 1, .align_items = .end, .padding = .{ .left = theme.s2, .right = theme.s2 } }, null);
            defer f.c.end();
            if (self.notice) |notice| f.wrapped(f.string(notice), .{ .type = theme.small, .dim = true, .alignment = .end });
        }
        if (button.button(f, f.string(.use_lyrics), .{ .icon = .check, .primary = true, .state = if (self.found.items.len == 0) .disabled else state })) self.choose();
        return wants_file;
    }
};

/// The first lines of `result`, down and then across. The second column is under the sources.
fn firstLines(f: Frame, result: link.Result, width: f32) void {
    f.text(f.string(.preview), .{ .type = theme.small, .dim = true });
    _ = f.c.open(.{ .direction = .row }, null);
    defer f.c.end();
    var rest = result.lines;
    for ([_]f32{ width - results.columns, results.columns }, [_]f32{ theme.s4, 0 }) |room, gap| {
        _ = f.c.open(.{ .width = .{ .px = room }, .gap = theme.s1 }, null);
        defer f.c.end();
        const here = rest[0..@min(rest.len, theme.lines_down)];
        rest = rest[here.len..];
        for (here) |line| {
            _ = f.c.open(.{ .direction = .row }, null);
            defer f.c.end();
            f.text(clock(f, @divFloor(line.start, theme.second)), .{ .dim = true, .width = theme.line_time_column });
            f.text(line.text, .{ .width = room - theme.line_time_column - gap });
        }
    }
}

/// What there is of `parts`, with a dot between two.
fn joined(f: Frame, parts: []const []const u8) []const u8 {
    var all: []const u8 = "";
    for (parts) |part| {
        if (part.len > 0) all = f.c.print("{s}{s}{s}", .{ all, if (all.len > 0) " · " else "", part });
    }
    return all;
}

/// As people read a length: whole seconds, of which the difference is one too.
fn seconds(duration: types.Ms) types.Ms {
    // A service may give the largest length there is: nothing is added to it.
    return @divFloor(duration, theme.second) + @intFromBool(@mod(duration, theme.second) >= theme.second / 2);
}

fn clock(f: Frame, whole: types.Ms) []const u8 {
    const count: u64 = @intCast(@max(0, whole));
    return f.c.print("{d}:{d:0>2}", .{ count / theme.minute, count % theme.minute });
}

fn length(f: Frame, duration: ?types.Ms) []const u8 {
    return clock(f, seconds(duration orelse return ""));
}

fn difference(f: Frame, duration: ?types.Ms, track: ?types.Ms) []const u8 {
    const more = seconds(duration orelse return "") - seconds(track orelse return "");
    if (more == 0) return f.string(.same);
    return f.counted(if (more > 0) .longer else .shorter, @abs(more));
}

fn sameSong(in_use: ?types.SongId, song: types.SongId) bool {
    const used = in_use orelse return false;
    return used.provider == song.provider and std.mem.eql(u8, used.id, song.id);
}
