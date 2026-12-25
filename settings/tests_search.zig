//! The search window against a stand-in for the resident program, over a real socket.

const std = @import("std");
const testing = std.testing;
const nanoui = @import("nanoui");
const link = @import("link");
const types = @import("types");
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const Line = @import("tests_connection.zig").Line;
const Search = @import("search.zig").Search;
const Frame = @import("frame.zig").Frame;
const titlebar = @import("titlebar.zig");
const button_layout = @import("button_layout.zig");
const ui = nanoui.ui;
const gpa = testing.allocator;

const track: types.Track = .{ .title = "Echoes", .artist = "Shen Yao", .album = "Summer", .duration = 252_000 };
const other: types.Track = .{ .title = "Another", .artist = "Lin" };

fn result(id: []const u8, title: []const u8, duration: ?types.Ms) link.Result {
    return .{ .song = .{ .provider = .netease, .id = id }, .title = title, .artist = "Singer", .album = "", .duration = duration, .timing = .word, .lines = &.{
        .{ .start = 14_900, .text = "one" }, .{ .start = 61_000, .text = "two" },
    }, .in_use = false };
}

/// Where the second row and the first field are.
const second_row = 280;
const title_field = 148;

const Bench = struct {
    line: Line,
    search: Search,
    tester: ui.Tester,
    files: usize = 0,

    fn init(self: *Bench) !void {
        icons.register();
        self.files = 0;
        try self.line.init();
        errdefer self.line.deinit();
        self.search = .init(gpa, &self.line.connection, .init(gpa, testing.io, self, nothing));
        errdefer self.search.deinit();
        try self.tester.init(gpa, .init(self, view), .{ .width = theme.window_width, .height = theme.window_height, .scale = 1 });
    }

    /// The window has got its song and searched for it.
    fn initWithSong(self: *Bench) !void {
        try self.init();
        errdefer self.deinit();
        try self.tell(.{ .song = .{ .number = 1, .track = track, .cover = null } });
        try self.expectSearch(1, 1, "Echoes", "Shen Yao");
    }

    fn initWithResults(self: *Bench) !void {
        try self.initWithSong();
        errdefer self.deinit();
        try self.find(1, 1, &.{ result("a", "First", 252_400), result("b", "Second", 237_600) });
        try self.tell(.{ .searched = .{ .song = 1, .search = 1, .incomplete = false } });
    }

    fn deinit(self: *Bench) void {
        self.tester.deinit();
        self.search.deinit();
        self.line.deinit();
    }

    fn nothing(_: ?*anyopaque) callconv(.c) void {}

    fn view(self: *Bench, c: *ui.Context) void {
        _ = c.open(.{ .width = .fill, .height = .fill }, null);
        defer c.end();
        const f: Frame = .init(c, .en);
        _ = titlebar.titleBar(f, "", button_layout.default, false);
        if (self.search.show(f)) self.files += 1;
    }

    fn tell(self: *Bench, message: link.ToWindow) !void {
        try self.line.server.send(message);
        try self.line.connection.client.handle(std.posix.POLL.IN);
        try self.search.take(self.line.connection.client.next().?.message);
        self.tester.settle(0.3);
    }

    fn find(self: *Bench, song: u32, search: u32, songs: []const link.Result) !void {
        try self.tell(.{ .results = .{ .song = song, .search = search, .songs = songs } });
    }

    fn click(self: *Bench, text: []const u8) !void {
        try self.tester.clickText(text);
        self.tester.settle(0.3);
    }

    fn expectSearch(self: *Bench, song: u32, number: u32, title: []const u8, artist: []const u8) !void {
        try self.line.expect(&.{.{ .search = .{ .song = song, .number = number, .title = title, .artist = artist } }});
    }

    fn expectChoice(self: *Bench, song: u32, id: []const u8) !void {
        try self.line.expect(&.{.{ .choose = .{ .song = song, .lyrics = .{ .provider = .netease, .id = id } } }});
    }

    fn expectShown(self: *Bench, texts: []const []const u8) !void {
        for (texts) |text| if (!self.tester.hasText(text)) {
            std.debug.print("not shown: {s}\n", .{text});
            return error.NotShown;
        };
    }
};

test "a song is searched for by itself, and Enter, the button and Try again search for what was typed" {
    var b: Bench = undefined;
    try b.initWithSong();
    defer b.deinit();
    try b.expectShown(&.{ "Shen Yao · Summer · 4:12", "Searching…" });
    // Nothing else can start one while it goes on.
    try b.click("Search");
    try b.line.expect(&.{});
    b.tester.click(300, title_field);
    b.tester.typeText(" II");
    try b.line.expect(&.{});
    b.tester.key(.enter);
    try b.expectSearch(1, 2, "Echoes II", "Shen Yao");
    b.tester.click(600, title_field);
    b.tester.typeText("!");
    b.tester.key(.enter);
    try b.expectSearch(1, 3, "Echoes II", "Shen Yao!");
    try b.tell(.{ .searched = .{ .song = 1, .search = 3, .incomplete = false } });
    try b.expectShown(&.{ "No lyrics found", "Try another title or artist" });
    try b.click("Search");
    try b.expectSearch(1, 4, "Echoes II", "Shen Yao!");
    try b.tell(.{ .searched = .{ .song = 1, .search = 4, .incomplete = true } });
    try b.expectShown(&.{"Cannot connect"});
    try b.click("Try again");
    try b.expectSearch(1, 5, "Echoes II", "Shen Yao!");
    try b.expectShown(&.{"Searching…"});
}

test "Enter that ends a composition does not search, in either field" {
    var b: Bench = undefined;
    try b.initWithSong();
    defer b.deinit();
    for ([_]f32{ 300, 600 }) |x| {
        b.tester.click(x, title_field);
        b.tester.textOps(&.{.{ .set_marked = .{ .text = "ni", .sel_start = 2, .sel_len = 0 } }});
        b.tester.key(.enter);
        b.tester.textOps(&.{.{ .insert = "你" }});
        try b.line.expect(&.{});
    }
    b.tester.key(.enter);
    try b.expectSearch(1, 2, "Echoes你", "Shen Yao你");
}

test "more about the same song keeps what was typed, the results and the selection" {
    var b: Bench = undefined;
    try b.initWithResults();
    defer b.deinit();
    try b.expectShown(&.{ "2 lyrics found", "Same", "−14 s", "3:58", "one", "0:14", "1:01" });
    b.tester.click(300, title_field);
    b.tester.typeText(" II");
    b.tester.click(200, second_row);
    var more = track;
    more.duration = 237_000;
    more.album = "Winter";
    try b.tell(.{ .song = .{ .number = 1, .track = more, .cover = null } });
    try b.line.expect(&.{});
    try b.expectShown(&.{ "Shen Yao · Winter · 3:57", "Echoes II", "+15 s", "+1 s", "First" });
    try testing.expectEqual(1, b.search.selected);
    // Without a length there is nothing to compare with.
    more.duration = null;
    try b.tell(.{ .song = .{ .number = 1, .track = more, .cover = null } });
    try b.expectShown(&.{ "Shen Yao · Winter", "3:58" });
    try testing.expect(!b.tester.hasText("+1 s"));
}

test "another song drops the results, fills the fields and is searched for" {
    var b: Bench = undefined;
    try b.initWithResults();
    defer b.deinit();
    b.tester.click(300, title_field);
    b.tester.typeText(" II");
    b.tester.click(200, second_row);
    try b.click("Mark as having no lyrics");
    try b.line.expect(&.{.{ .no_lyrics = .{ .song = 1 } }});
    try b.tell(.{ .song = .{ .number = 2, .track = other, .cover = null } });
    try b.expectSearch(2, 2, "Another", "Lin");
    try b.expectShown(&.{"Searching…"});
    // What is said about the one before is not for this one.
    try b.find(1, 2, &.{result("a", "First", null)});
    try b.tell(.{ .searched = .{ .song = 1, .search = 2, .incomplete = true } });
    try b.tell(.{ .not_saved = .{ .song = 1 } });
    try b.expectShown(&.{"Searching…"});
    try testing.expect(!b.tester.hasText("Not saved. Try again."));
    try b.find(2, 2, &.{ result("c", "Third", null), result("d", "Fourth", null) });
    // The answer to the last decision is not waited for, and the first one is selected.
    try b.click("Use these lyrics");
    try b.expectChoice(2, "c");
    try b.tell(.{ .chosen = .{ .song = 1 } });
    try b.click("Use these lyrics");
    try b.line.expect(&.{});
}

test "undo does not bring back what was typed for another song" {
    var b: Bench = undefined;
    try b.initWithSong();
    defer b.deinit();
    for ([_]f32{ 300, 600 }) |x| {
        b.tester.click(x, title_field);
        b.tester.typeText(" II");
    }
    try b.tell(.{ .song = .{ .number = 2, .track = other, .cover = null } });
    try b.expectSearch(2, 2, "Another", "Lin");
    for ([_]f32{ 300, 600 }) |x| {
        b.tester.click(x, title_field);
        _ = b.tester.shortcut(ui.undoShortcut(.undo));
    }
    b.tester.key(.enter);
    try b.expectSearch(2, 3, "Another", "Lin");
}

test "what went wrong is not told any more once something else is typed" {
    var b: Bench = undefined;
    try b.initWithResults();
    defer b.deinit();
    for ([_]f32{ 300, 600 }) |x| {
        try b.tell(.{ .not_saved = .{ .song = 1 } });
        try b.expectShown(&.{"Not saved. Try again."});
        b.tester.click(x, title_field);
        try b.expectShown(&.{"Not saved. Try again."});
        b.tester.typeText("!");
        b.tester.frame();
        try testing.expect(!b.tester.hasText("Not saved. Try again."));
    }
}

test "answers for an older search are ignored" {
    var b: Bench = undefined;
    try b.initWithResults();
    defer b.deinit();
    b.tester.click(200, second_row);
    try b.click("Search");
    try b.expectSearch(1, 2, "Echoes", "Shen Yao");
    try b.expectShown(&.{"Searching…"});
    try b.find(1, 1, &.{result("a", "First", null)});
    try b.tell(.{ .searched = .{ .song = 1, .search = 1, .incomplete = false } });
    try b.expectShown(&.{"Searching…"});
    try testing.expect(!b.tester.hasText("First"));
    try b.find(1, 2, &.{result("c", "Third", null)});
    try b.expectShown(&.{ "Third", "1 lyrics found" });
    try testing.expectEqual(0, b.search.selected);
}

test "results come source by source under the selected one, and a source that failed is told" {
    var b: Bench = undefined;
    try b.initWithResults();
    defer b.deinit();
    b.tester.click(200, second_row);
    try b.find(1, 1, &.{result("c", "Third", null)});
    try b.expectShown(&.{ "First", "Second", "Third", "3 lyrics found" });
    try testing.expectEqual(1, b.search.selected);
    try b.tell(.{ .searched = .{ .song = 1, .search = 1, .incomplete = true } });
    try b.expectShown(&.{ "First", "3 lyrics found, some sources could not be reached" });
}

test "the mark is where the program has it, and moves with it" {
    var b: Bench = undefined;
    try b.initWithSong();
    defer b.deinit();
    var used = result("a", "First", null);
    used.in_use = true;
    try b.find(1, 1, &.{ used, result("b", "Second", null) });
    const first = b.tester.findText("In use").?.y;
    try b.tell(.{ .in_use = .{ .provider = .netease, .id = "b" } });
    try testing.expectEqual(first + theme.result_height, b.tester.findText("In use").?.y);
    // The same number at another source is another song.
    try b.tell(.{ .in_use = .{ .provider = .kugou, .id = "b" } });
    try testing.expect(!b.tester.hasText("In use"));
    try b.tell(.{ .in_use = null });
    try testing.expect(!b.tester.hasText("In use"));
}

test "the button, a double click and Enter choose, and the window goes on" {
    var b: Bench = undefined;
    try b.initWithResults();
    defer b.deinit();
    try b.click("Use these lyrics");
    try b.expectChoice(1, "a");
    try b.tell(.{ .chosen = .{ .song = 1 } });
    b.tester.doubleClick(200, second_row);
    try b.expectChoice(1, "b");
    try b.tell(.{ .chosen = .{ .song = 1 } });
    b.tester.key(.up);
    b.tester.key(.enter);
    try b.expectChoice(1, "a");
}

test "without a row nothing can be used" {
    var b: Bench = undefined;
    try b.initWithSong();
    defer b.deinit();
    try b.click("Use these lyrics");
    try b.line.expect(&.{});
}

test "a decision is made once until it has an answer, and a failure is told until the next action" {
    var b: Bench = undefined;
    try b.initWithResults();
    defer b.deinit();
    const answers = [_]struct { link.ToWindow, []const u8 }{
        .{ .{ .not_saved = .{ .song = 1 } }, "Not saved. Try again." },
        .{ .{ .file_refused = .{ .song = 1, .path = "/a", .reason = .unreadable } }, "Cannot read the file" },
        .{ .{ .file_refused = .{ .song = 1, .path = "/a", .reason = .too_large } }, "The file is too large" },
        .{ .{ .file_refused = .{ .song = 1, .path = "/a", .reason = .no_timed_lines } }, "The file has no lyric timing" },
        .{ .{ .chosen = .{ .song = 1 } }, "Saved" },
    };
    for (answers) |answer| {
        try b.click("Mark as having no lyrics");
        try b.line.expect(&.{.{ .no_lyrics = .{ .song = 1 } }});
        for (answers) |old| try testing.expect(!b.tester.hasText(old[1]));
        for ([_][]const u8{ "Mark as having no lyrics", "Choose a lyrics file…", "Use these lyrics" }) |button| try b.click(button);
        b.tester.doubleClick(200, second_row);
        try b.line.expect(&.{});
        try testing.expectEqual(0, b.files);
        try b.tell(answer[0]);
        try b.expectShown(&.{answer[1]});
        b.tester.click(200, second_row - theme.result_height);
        try testing.expect(!b.tester.hasText(answer[1]));
    }
    for ([_][]const u8{ "Mark as having no lyrics", "Search" }) |button| {
        try b.tell(answers[0][0]);
        try b.expectShown(&.{answers[0][1]});
        try b.click(button);
        try testing.expect(!b.tester.hasText(answers[0][1]));
    }
}

test "a saved choice is told until something else is typed, searched or played" {
    var b: Bench = undefined;
    try b.initWithResults();
    defer b.deinit();
    const Next = enum { typing, search, song };
    for (std.enums.values(Next), 0..) |next, round| {
        try b.tell(.{ .chosen = .{ .song = 1 } });
        try b.expectShown(&.{"Saved"});
        switch (next) {
            .typing => {
                b.tester.click(300, title_field);
                b.tester.typeText("!");
            },
            .search => {
                try b.click("Search");
                try b.expectSearch(1, @intCast(round + 1), "Echoes!", "Shen Yao");
            },
            .song => {
                try b.tell(.{ .song = .{ .number = 2, .track = other, .cover = null } });
                try b.expectSearch(2, @intCast(round + 1), "Another", "Lin");
            },
        }
        b.tester.frame();
        try testing.expect(!b.tester.hasText("Saved"));
    }
}

test "a file is for the song that the dialog was opened for" {
    var b: Bench = undefined;
    try b.initWithResults();
    defer b.deinit();
    try b.click("Choose a lyrics file…");
    try testing.expectEqual(1, b.files);
    b.search.takeFile("/music/a.lrc");
    try b.line.expect(&.{.{ .choose_file = .{ .song = 1, .path = "/music/a.lrc" } }});
    try b.tell(.{ .chosen = .{ .song = 1 } });
    // It cannot be told to the program, whose answer would then be waited for in vain.
    b.search.takeFile("/music/\xff.lrc");
    b.tester.frame();
    try b.expectShown(&.{"Cannot read the file"});
    try b.click("Choose a lyrics file…");
    try testing.expect(!b.tester.hasText("Cannot read the file"));
    try b.tell(.{ .song = .{ .number = 2, .track = other, .cover = null } });
    try b.expectSearch(2, 2, "Another", "Lin");
    b.search.takeFile("/music/a.lrc");
    try b.line.expect(&.{});
    try b.click("Mark as having no lyrics");
    try b.line.expect(&.{.{ .no_lyrics = .{ .song = 2 } }});
}

test "without a song there is only the message" {
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    try b.tell(.{ .song = .{ .number = 1, .track = null, .cover = null } });
    try b.expectShown(&.{ "No song is playing", "Play a song to choose lyrics" });
    try testing.expect(!b.tester.hasText("Search"));
    try testing.expect(!b.tester.hasText("Use these lyrics"));
    try b.line.expect(&.{});
}

test "in a larger window the list takes the height and the titles the width" {
    var b: Bench = undefined;
    try b.initWithResults();
    defer b.deinit();
    const before = [_]ui.Rect{ b.tester.findText("Source").?, b.tester.findText("Preview").?, b.tester.findText("First").? };
    b.tester.resize(theme.window_width + 100, theme.window_height + theme.result_height);
    b.tester.settle(0.3);
    const after = [_]ui.Rect{ b.tester.findText("Source").?, b.tester.findText("Preview").?, b.tester.findText("First").? };
    try testing.expectEqual([2]f32{ before[0].x + 100, before[0].y }, [2]f32{ after[0].x, after[0].y });
    try testing.expectEqual([2]f32{ before[1].x, before[1].y + theme.result_height }, [2]f32{ after[1].x, after[1].y });
    try testing.expectEqual(before[2], after[2]);
    // The fifth row is seen without scrolling.
    try b.find(1, 1, &.{ result("c", "Third", null), result("d", "Fourth", null), result("e", "Fifth", null) });
    b.tester.click(200, second_row + 3 * theme.result_height);
    try testing.expectEqual(4, b.search.selected);
}

test "the results of another search are seen from the top" {
    var b: Bench = undefined;
    try b.initWithSong();
    defer b.deinit();
    var many: [9]link.Result = @splat(result("b", "Row", null));
    many[0] = result("a", "First", null);
    try b.find(1, 1, &many);
    const top = b.tester.findText("First").?;
    b.tester.scroll(200, second_row, -1000);
    b.tester.settle(1);
    try testing.expect(b.tester.findText("First") == null or b.tester.findText("First").?.y < top.y);
    try b.click("Search");
    try b.expectSearch(1, 2, "Echoes", "Shen Yao");
    try b.find(1, 2, &many);
    try testing.expectEqual(top, b.tester.findText("First").?);
}

/// Waits for the thread, and does what the main thread would do then.
fn readCover(b: *Bench) !void {
    const cover = &b.search.cover;
    while (cover.picture.busy()) try testing.io.sleep(.fromMilliseconds(1), .awake);
    @TypeOf(cover.*).onRead(cover);
    while (cover.picture.busy()) try testing.io.sleep(.fromMilliseconds(1), .awake);
}

test "a cover is read once, goes when the program has none, and a broken one is none" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "good", .data = @embedFile("testdata/two.png") });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "broken", .data = "no picture" });
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const good = try tmp.dir.realPathFileAlloc(testing.io, "good", arena.allocator());
    const broken = try tmp.dir.realPathFileAlloc(testing.io, "broken", arena.allocator());
    var b: Bench = undefined;
    try b.init();
    defer b.deinit();
    for ([_]?[]const u8{ good, good, null, good, broken }, [_]usize{ 1, 1, 1, 1, 2 }, [_]bool{ true, true, false, true, false }) |path, count, shown| {
        try b.tell(.{ .song = .{ .number = 1, .track = track, .cover = path } });
        try readCover(&b);
        b.tester.frame();
        try testing.expectEqual(count, b.search.cover.count);
        try testing.expectEqual(shown, b.search.cover.image() != null);
    }

    // Another song's picture may have the same name, also with a message without one between.
    for ([_]?[]const u8{ good, null, good }, [_]u32{ 1, 2, 2 }, [_]usize{ 3, 3, 4 }) |path, song, count| {
        try b.tell(.{ .song = .{ .number = song, .track = track, .cover = path } });
        try readCover(&b);
        b.tester.frame();
        try testing.expectEqual(count, b.search.cover.count);
        try testing.expectEqual(song == 1, b.search.cover.image() != null);
        if (song == 1) try tmp.dir.writeFile(testing.io, .{ .sub_path = "good", .data = "no picture" });
    }
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "good", .data = @embedFile("testdata/two.png") });

    // While one is still read, the next one waits, and the window does not.
    const cover = &b.search.cover;
    cover.picture.deinit();
    cover.picture = .{ .gpa = gpa };
    var read: std.Io.Event = .unset;
    cover.picture.thread = try .spawn(.{}, std.Io.Event.waitUncancelable, .{ &read, testing.io });
    try cover.set(good, 3);
    try testing.expectEqual(4, cover.count);
    read.set(testing.io);
    cover.picture.done.store(true, .release);
    try readCover(&b);
    try testing.expect(cover.image() != null);
}

test "the largest length a service can give is shown" {
    var b: Bench = undefined;
    try b.initWithSong();
    defer b.deinit();
    try b.find(1, 1, &.{result("a", "First", std.math.maxInt(types.Ms))});
    try b.expectShown(&.{"First"});
}
