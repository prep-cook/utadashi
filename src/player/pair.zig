//! Which browser's own service counts the playback a bridge names.
//!
//! The desktop's browser extension tells a song's names and URL well, but its position
//! and length add up over every song one media element has played (KDE bug 489358).
//! The browser's own service is right about both, and often names only the page.
//!
//! The rule: the browser's title is the bridge's, or begins with it and then " - ", " | "
//! or "_", and the artists do not differ. A page's count of news, "(10) ", may stand before
//! it. Limits: a page title that puts anything else before the song's name, or another
//! separator after it, is not recognised, and the bridge then counts alone; lengths and positions are no evidence, as the bridge's are the
//! doubtful ones; of two that match, the status must tell them apart.

const std = @import("std");
const types = @import("types");
const selection = @import("selection.zig");
const tracking = @import("tracker.zig");

const Ms = types.Ms;
const Track = types.Track;

/// Whether a browser's service that tells `browser` plays the song `named`.
pub fn sameSong(named: Track, browser: Track) bool {
    if (!continues(browser.title, named.title) and !continues(withoutCount(browser.title), named.title)) return false;
    return named.artist.len == 0 or browser.artist.len == 0 or std.mem.eql(u8, named.artist, browser.artist);
}

/// Whether `page` is `title`, alone or before a separator and the name of the site.
fn continues(page: []const u8, title: []const u8) bool {
    const rest = std.mem.cutPrefix(u8, page, title) orelse return false;
    if (rest.len == 0) return true;
    return for ([_][]const u8{ " - ", " | ", "_" }) |separator| {
        if (std.mem.startsWith(u8, rest, separator)) break true;
    } else false;
}

/// `page` without the number of unread news that a site puts before it.
fn withoutCount(page: []const u8) []const u8 {
    const rest = std.mem.cutPrefix(u8, page, "(") orelse return page;
    const digits = std.mem.findNone(u8, rest, "0123456789+") orelse return page;
    if (digits == 0) return page;
    return std.mem.cutPrefix(u8, rest[digits..], ") ") orelse page;
}

/// The index in `players` of the one that counts for `followed`, null when `followed`
/// counts for itself. The one already paired stays through a moment in which only one
/// of the two has announced a pause.
pub fn choose(followed: *const tracking.Player, players: []const tracking.Player) ?usize {
    if (!selection.isBridge(followed.name)) return null;
    var kept: ?usize = null;
    var agreeing: ?usize = null;
    var agree: usize = 0;
    for (players, 0..) |player, i| {
        if (!selection.isBrowser(player.name) or player.status == .stopped or player.clock.anchor == null) continue;
        if (!sameSong(followed.track, player.track)) continue;
        if (player.paired) kept = i;
        if (player.status == followed.status) {
            agreeing = i;
            agree += 1;
        }
    }
    if (kept) |i| {
        if (players[i].status == followed.status or agree == 0) return i;
    }
    return if (agree == 1) agreeing else null;
}

const chrome = selection.prefix ++ "chromium.instance1";
const brave = selection.prefix ++ "brave.instance2";
const plasma = selection.prefix ++ "plasma-browser-integration";

/// A tracker and what a test tells its players.
const Bench = struct {
    tracker: tracking.Tracker = .{ .gpa = std.testing.allocator },

    const Told = struct {
        title: []const u8,
        artist: []const u8 = "",
        position: Ms = 0,
        length: ?Ms = null,
        status: selection.Status = .playing,
        url: []const u8 = "",
    };

    fn tell(self: *Bench, name: []const u8, told: Told, now: Ms) !void {
        try self.tracker.apply(try self.tracker.add(name), .{
            .status = told.status,
            .position = told.position,
            .track = .{ .title = told.title, .artist = told.artist, .duration = told.length, .url = told.url },
        }, now);
    }

    fn expect(self: *Bench, title: []const u8, position: Ms, length: ?Ms, now: Ms) !void {
        const followed = self.tracker.followed().?;
        try std.testing.expectEqualStrings(title, followed.believed().title);
        try std.testing.expectEqual(length, followed.believed().duration);
        try std.testing.expectEqual(position, self.tracker.timing().?.clock.position(now));
    }

    fn deinit(self: *Bench) void {
        self.tracker.deinit();
    }
};

test "a browser's title is the bridge's song only as it stands or before a separator" {
    const named: Track = .{ .title = "Love", .artist = "x" };
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "Love", "x", true },
        .{ "Love", "", true },
        .{ "Love | YouTube Music", "", true },
        .{ "Love - YouTube", "", true },
        .{ "Love Story", "", false },
        .{ "Love (Live)", "x", false },
        .{ "(10) Love - YouTube", "", true },
        .{ "(99+) Love", "", true },
        .{ "Love_哔哩哔哩_bilibili", "", true },
        .{ "() Love", "", false },
        .{ "(Live) Love", "", false },
        .{ "(10) Love Story", "", false },
        .{ "Love", "y", false },
        .{ "", "", false },
    }) |case| {
        try std.testing.expectEqual(case[2], sameSong(named, .{ .title = case[0], .artist = case[1] }));
    }
    try std.testing.expect(sameSong(.{ .title = "Love" }, named));
    try std.testing.expect(sameSong(.{ .title = "(1) Love" }, .{ .title = "(1) Love" }));
}

test "a playlist the bridge adds up is counted by the browser, also after it leaves" {
    var bench: Bench = .{};
    defer bench.deinit();
    var now: Ms = 0;
    var total: Ms = 0;
    for ([_]struct { []const u8, []const u8, Ms }{
        .{ "a", "a | YouTube Music", 200_000 },
        .{ "b", "b | YouTube Music", 180_000 },
        .{ "c", "c | YouTube Music", 240_000 },
    }) |song| {
        const title, const page, const length = song;
        total += length;
        // The bridge first, the browser's title late.
        try bench.tell(plasma, .{ .title = title, .artist = "x", .position = total - length + 100, .length = total }, now + 100);
        try bench.tell(chrome, .{ .title = page, .position = 400, .length = length }, now + 400);
        try bench.expect(title, 400, length, now + 400);
        try std.testing.expectEqualStrings("x", bench.tracker.followed().?.track.artist);
        try bench.tell(chrome, .{ .title = page, .position = 50_000, .length = length }, now + 50_000);
        try bench.expect(title, 50_000, length, now + 50_000);
        now += length;
    }
    const before = now - 240_000 + 60_000;
    try bench.tell(chrome, .{ .title = "c | YouTube Music", .position = 60_000, .length = 240_000 }, before);
    try bench.tracker.remove(chrome);
    try bench.expect("c", 60_000, 240_000, before);
    // Its own reports go on from there.
    bench.tracker.followed().?.clock.sample(total - 240_000 + 61_000, before + 1000);
    try bench.expect("c", 61_000, 240_000, before + 1000);
}

test "the bridge joining a browser and leaving it keeps the song and its place" {
    var bench: Bench = .{};
    defer bench.deinit();
    try bench.tell(chrome, .{ .title = "a", .artist = "x", .position = 50_000, .length = 200_000 }, 0);
    try bench.tell(plasma, .{ .title = "a", .artist = "x", .position = 49_700, .length = 200_000, .url = "u" }, 0);
    try std.testing.expectEqualStrings(plasma, bench.tracker.followed().?.name);
    try bench.expect("a", 50_000, 200_000, 0);
    // The browser names its page from now on, which starts no other song for it.
    try bench.tell(chrome, .{ .title = "a | YouTube Music", .position = 51_000, .length = 200_000 }, 1000);
    try bench.expect("a", 51_000, 200_000, 1000);
    try bench.tracker.remove(plasma);
    try std.testing.expectEqualStrings(chrome, bench.tracker.followed().?.name);
    try bench.expect("a", 51_000, 200_000, 1000);
    try bench.tell(chrome, .{ .title = "a | YouTube Music", .position = 52_000, .length = 200_000 }, 2000);
    try bench.expect("a", 52_000, 200_000, 2000);
    try std.testing.expectEqualStrings("x", bench.tracker.followed().?.track.artist);
    try std.testing.expectEqualStrings("u", bench.tracker.followed().?.track.url);
    // The next song is the browser's own again.
    try bench.tell(chrome, .{ .title = "b | YouTube Music", .position = 100, .length = 100_000 }, 3000);
    try bench.expect("b | YouTube Music", 100, 100_000, 3000);
    try std.testing.expectEqualStrings("", bench.tracker.followed().?.track.url);
}

test "a pause announced by one of the two first leaves the bridge followed" {
    var bench: Bench = .{};
    defer bench.deinit();
    try bench.tell(plasma, .{ .title = "a", .position = 900_000 }, 0);
    try bench.tell(chrome, .{ .title = "a - YouTube", .position = 1000 }, 0);
    bench.tracker.announce(bench.tracker.find(plasma).?, .{ .status = .paused }, 500);
    try std.testing.expectEqualStrings(plasma, bench.tracker.followed().?.name);
    try std.testing.expectEqualStrings(chrome, bench.tracker.timing().?.name);
    bench.tracker.announce(bench.tracker.find(chrome).?, .{ .status = .paused }, 500);
    try bench.expect("a", 1500, null, 9000);
}

test "a browser on another song is not mixed in" {
    var bench: Bench = .{};
    defer bench.deinit();
    try bench.tell(plasma, .{ .title = "a", .position = 5000, .length = 100_000 }, 0);
    try bench.tell(chrome, .{ .title = "other", .position = 70_000, .length = 300_000 }, 0);
    try bench.expect("a", 5000, 100_000, 0);
    // The paired one moves on before the bridge does.
    try bench.tell(chrome, .{ .title = "a", .position = 5200, .length = 100_000 }, 0);
    try bench.expect("a", 5200, 100_000, 0);
    try bench.tell(chrome, .{ .title = "b", .position = 100, .length = 300_000 }, 100);
    try bench.expect("a", 5100, 100_000, 100);
    // Nothing of its length stays with the bridge's next song.
    try bench.tell(plasma, .{ .title = "c", .position = 0, .length = 50_000 }, 200);
    try bench.expect("c", 0, 50_000, 200);
}

test "of two browsers the status must tell which plays" {
    var bench: Bench = .{};
    defer bench.deinit();
    try bench.tell(chrome, .{ .title = "a", .position = 7000, .status = .paused }, 0);
    try bench.tell(plasma, .{ .title = "a", .position = 5000 }, 0);
    // A paused one alone is not taken up.
    try bench.expect("a", 5000, null, 0);
    try bench.tell(brave, .{ .title = "a", .position = 5100 }, 0);
    try bench.expect("a", 5100, null, 0);
    // Both play: the pair made stays, and is not remade by chance once it is gone.
    try bench.tell(chrome, .{ .title = "a", .position = 7000 }, 0);
    try std.testing.expectEqualStrings(brave, bench.tracker.timing().?.name);
    // The paired one pauses and the other plays on: that one counts.
    try bench.tell(brave, .{ .title = "a", .position = 5100, .status = .paused }, 0);
    try std.testing.expectEqualStrings(chrome, bench.tracker.timing().?.name);
}

test "two that match alike leave the bridge alone" {
    var bench: Bench = .{};
    defer bench.deinit();
    try bench.tell(chrome, .{ .title = "a", .position = 7000 }, 0);
    try bench.tell(brave, .{ .title = "a", .position = 9000 }, 0);
    try bench.tell(plasma, .{ .title = "a", .position = 5000 }, 0);
    try bench.expect("a", 5000, null, 0);
}

/// Recorded on 2026-12-25 from YouTube Music with the extension switched on in the
/// middle of a song, and at the change to the next one: time, service, status,
/// position and length in microseconds, title, artist, URL. A service with no status
/// was not on the bus. The fields are separated here by semicolons.
const recorded =
    \\05:38:34.6;chromium;Playing;10304150;204901000;dandelion;Ariana Grande;
    \\05:38:35.1;chromium;Playing;10907023;204901000;dandelion;Ariana Grande;
    \\05:38:35.6;chromium;
    \\05:38:36.1;plasma-browser-integration;Playing;11;205000000;dandelion;Ariana Grande;https://music.youtube.com/watch?v=qN4nWpW1UMA
    \\05:38:36.1;chromium;
    \\05:38:36.6;chromium;Playing;320313;204901000;dandelion | YouTube Music;;
    \\05:38:36.6;plasma-browser-integration;Playing;117777;204901000;dandelion;Ariana Grande;https://music.youtube.com/watch?v=qN4nWpW1UMA
    \\05:38:37.1;chromium;Playing;824408;204901000;dandelion | YouTube Music;;
    \\05:38:37.1;plasma-browser-integration;Playing;770152;204901000;dandelion;Ariana Grande;https://music.youtube.com/watch?v=qN4nWpW1UMA
    \\05:38:37.6;chromium;Playing;1326641;204901000;dandelion | YouTube Music;;
    \\05:38:37.7;plasma-browser-integration;Playing;1296910;204901000;dandelion;Ariana Grande;https://music.youtube.com/watch?v=qN4nWpW1UMA
    \\05:38:38.2;chromium;Playing;1828350;204901000;dandelion | YouTube Music;;
    \\05:38:57.2;chromium;Playing;20941609;204901000;dandelion | YouTube Music;;
    \\05:38:57.2;plasma-browser-integration;Playing;20688836;204901000;dandelion;Ariana Grande;https://music.youtube.com/watch?v=qN4nWpW1UMA
    \\05:38:57.7;chromium;
    \\05:38:57.7;plasma-browser-integration;Paused;21212053;204901000;dandelion;Ariana Grande;https://music.youtube.com/watch?v=qN4nWpW1UMA
    \\05:38:58.2;plasma-browser-integration;Playing;12;172000000;Nonsense (Official Video);Sabrina Carpenter;https://music.youtube.com/watch?v=YcSP1ZUf1eQ&list=RDAMVMqN4nWpW1UMA
    \\05:38:58.2;chromium;
    \\05:38:58.7;plasma-browser-integration;Playing;151231;171901000;Nonsense (Official Video);Sabrina Carpenter;https://music.youtube.com/watch?v=YcSP1ZUf1eQ&list=RDAMVMqN4nWpW1UMA
    \\05:38:58.8;chromium;Playing;212576;171901000;Nonsense (Official Video) | YouTube Music;;
    \\05:38:59.3;plasma-browser-integration;Playing;687390;171901000;Nonsense (Official Video);Sabrina Carpenter;https://music.youtube.com/watch?v=YcSP1ZUf1eQ&list=RDAMVMqN4nWpW1UMA
    \\05:38:59.3;chromium;Playing;716706;171901000;Nonsense (Official Video) | YouTube Music;;
    \\05:38:59.8;plasma-browser-integration;Playing;957241;171901000;Nonsense (Official Video);Sabrina Carpenter;https://music.youtube.com/watch?v=YcSP1ZUf1eQ&list=RDAMVMqN4nWpW1UMA
;

test "the recorded switch and song change name each song once and follow the browser's clock" {
    var bench: Bench = .{};
    defer bench.deinit();
    var named: [4][]const u8 = undefined;
    var songs: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, recorded, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, ';');
        const time = fields.next().?;
        const now: Ms = try std.fmt.parseInt(Ms, time[3..5], 10) * 60_000 +
            try std.fmt.parseInt(Ms, time[6..8], 10) * 1000 + try std.fmt.parseInt(Ms, time[9..], 10) * 100;
        const name = if (std.mem.eql(u8, fields.next().?, "chromium")) chrome else plasma;
        const status = fields.next().?;
        if (status.len == 0) {
            try bench.tracker.remove(name);
            continue;
        }
        const position = @divTrunc(try std.fmt.parseInt(Ms, fields.next().?, 10), 1000);
        const length = @divTrunc(try std.fmt.parseInt(Ms, fields.next().?, 10), 1000);
        try bench.tell(name, .{
            .status = if (std.mem.eql(u8, status, "Paused")) .paused else .playing,
            .position = position,
            .length = length,
            .title = fields.next().?,
            .artist = fields.next().?,
            .url = fields.next().?,
        }, now);
        const followed = bench.tracker.followed().?;
        const title = followed.track.title;
        if (songs == 0 or !std.mem.eql(u8, named[songs - 1], title)) {
            named[songs] = if (std.mem.eql(u8, title, "dandelion")) "dandelion" else "Nonsense (Official Video)";
            try std.testing.expectEqualStrings(named[songs], title);
            songs += 1;
        }
        if (bench.tracker.find(chrome)) |browser| {
            if (std.mem.startsWith(u8, browser.track.title, title)) {
                try std.testing.expectEqual(browser.clock.position(now), bench.tracker.timing().?.clock.position(now));
            }
        }
    }
    try std.testing.expectEqual(2, songs);
}
