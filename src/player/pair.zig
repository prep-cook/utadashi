//! Which browser's own service counts the playback a bridge names.
//!
//! The desktop's browser extension tells a song's names and URL well, but its position
//! and length add up over every song one media element has played (KDE bug 489358).
//! The browser's own service is right about both, and often names only the page.
//!
//! The rule by process: the bridge tells the process of its browser, which stands in the
//! name of Chrome's service too. If both also tell the same length, it is the same song,
//! whatever the titles: Chrome names the page while it is paused, and a page may write the
//! title in the other Chinese script. The bridge has added nothing up then, so it counts
//! itself: Chrome's position runs on through pauses (see `Clock.ahead`).
//!
//! The rule by title: the browser's title is the bridge's, or begins with it and then " - ", " | "
//! or "_", and the artists do not differ. A page's count of news, "(10) ", may stand before
//! it. " • " separates too, as at Spotify. Limits: a page title that puts anything else before the song's name, or another
//! separator after it, is not recognised, and the bridge then counts alone; lengths that
//! differ and positions are no evidence, as the bridge's are the doubtful ones; of two that match, the status must tell them apart,
//! but an established pair is also kept when both statuses agree.

const std = @import("std");
const types = @import("types");
const hanzi = @import("hanzi");
const selection = @import("selection.zig");
const tracking = @import("tracker.zig");

const Ms = types.Ms;
const Track = types.Track;

/// Whether a browser's service that tells `browser` plays the song `named`.
pub fn sameSong(named: Track, browser: Track) bool {
    if (!continues(browser.title, named.title) and !continues(withoutCount(browser.title), named.title)) return false;
    return !artistsDiffer(named, browser);
}

/// An artist that one side does not tell differs from none.
fn artistsDiffer(a: Track, b: Track) bool {
    return a.artist.len > 0 and b.artist.len > 0 and !std.mem.eql(u8, a.artist, b.artist);
}

/// How far the lengths told for one song by the bridge and the browser may be apart.
const length_tolerance: Ms = 1000;

/// Whether the service `browser` is of the process that the bridge speaks for.
fn sameProcess(bridge: tracking.Player, browser: tracking.Player) bool {
    const at = std.mem.findScalarLast(u8, browser.name, '.') orelse return false;
    const told = std.mem.cutPrefix(u8, browser.name[at + 1 ..], "instance") orelse return false;
    return bridge.process != 0 and bridge.process == std.fmt.parseInt(u32, told, 10) catch 0;
}

/// Whether the bridge's own position is right: it has the length that its browser tells.
pub fn countsRight(bridge: tracking.Player, browser: tracking.Player) bool {
    const named = bridge.track.duration orelse return false;
    const told = browser.track.duration orelse return false;
    return sameProcess(bridge, browser) and @abs(named - told) <= length_tolerance;
}

/// Whether both tell the same length, which songs do not share to the millisecond, and no
/// artists that differ.
pub fn sameLength(a: Track, b: Track) bool {
    return !artistsDiffer(a, b) and a.duration != null and a.duration == b.duration;
}

/// Whether `told` names the page instead of the song: Chrome does while it is paused, and
/// for a moment after. A page has no artist, and the length to the millisecond tells that
/// the song is the same.
pub fn namesPage(player: *tracking.Player, told: tracking.Snapshot) bool {
    if (!selection.isBrowser(player.name) or told.track.title.len == 0 or told.track.artist.len > 0) return false;
    if (player.track.title.len == 0 or !sameLength(player.track, told.track) or sameSong(player.track, told.track)) return false;
    const title = std.hash.Wyhash.hash(0, told.track.title);
    if (told.status == .paused) player.page = title;
    return player.page == title;
}

/// Whether `page` is `title`, alone or before a separator and the name of the site.
fn continues(page: []const u8, title: []const u8) bool {
    const rest = cutTitle(page, title) orelse return false;
    if (rest.len == 0) return true;
    return for ([_][]const u8{ " - ", " | ", "_", " • " }) |separator| {
        if (std.mem.startsWith(u8, rest, separator)) break true;
    } else false;
}

/// What follows `title` in `page`, null where that begins otherwise. A site may write one of
/// them in traditional Chinese and the other in simplified.
fn cutTitle(page: []const u8, title: []const u8) ?[]const u8 {
    const pages = std.unicode.Utf8View.init(page) catch return null;
    const titles = std.unicode.Utf8View.init(title) catch return null;
    var rest = pages.iterator();
    var wanted = titles.iterator();
    while (wanted.nextCodepoint()) |character| {
        if (sameSign(rest.nextCodepoint() orelse return null) != sameSign(character)) return null;
    }
    return page[rest.i..];
}

/// 著 stays itself in the table, as it has two simplified forms.
fn sameSign(character: u21) u21 {
    return if (character == '著') '着' else hanzi.simplify(character);
}

/// `page` without the number of unread news that a site puts before it.
fn withoutCount(page: []const u8) []const u8 {
    const rest = std.mem.cutPrefix(u8, page, "(") orelse return page;
    const digits = std.mem.findNone(u8, rest, "0123456789+") orelse return page;
    if (digits == 0) return page;
    return std.mem.cutPrefix(u8, rest[digits..], ") ") orelse page;
}

/// The index in `players` of the browser that plays what `followed` names, null when there
/// is none. The one already paired stays through a moment in which only one
/// of the two has announced a pause.
pub fn choose(followed: *const tracking.Player, players: []const tracking.Player) ?usize {
    if (!selection.isBridge(followed.name)) return null;
    // A browser known to be the bridge's own leaves no room for another.
    const own = for (players) |player| {
        if (selection.isBrowser(player.name) and sameProcess(followed.*, player)) break true;
    } else false;
    var kept: ?usize = null;
    var agreeing: ?usize = null;
    var agree: usize = 0;
    for (players, 0..) |player, i| {
        if (!selection.isBrowser(player.name) or player.status == .stopped or player.clock.anchor == null) continue;
        if (own and !sameProcess(followed.*, player)) continue;
        if (!sameSong(followed.track, player.track) and !countsRight(followed.*, player)) continue;
        if (own) return i;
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
        process: u32 = 0,
    };

    fn tell(self: *Bench, name: []const u8, told: Told, now: Ms) !void {
        try self.tracker.apply(try self.tracker.add(name), .{
            .status = told.status,
            .position = told.position,
            .process = told.process,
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
        .{ "Love • x", "", true },
        .{ "() Love", "", false },
        .{ "(Live) Love", "", false },
        .{ "(10) Love Story", "", false },
        .{ "Love", "y", false },
        .{ "Lov", "", false },
        .{ "", "", false },
    }) |case| {
        try std.testing.expectEqual(case[2], sameSong(named, .{ .title = case[0], .artist = case[1] }));
    }
    try std.testing.expect(sameSong(.{ .title = "Love" }, named));
    try std.testing.expect(sameSong(.{ .title = "太原有没有森林" }, .{ .title = "太原有沒有森林 | YouTube Music" }));
    try std.testing.expect(sameSong(.{ .title = "活着" }, .{ .title = "活著 | YouTube Music" }));
    try std.testing.expect(!sameSong(.{ .title = "太原有没有森林" }, .{ .title = "太原有沒有草原 | YouTube Music" }));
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

test "a title in either script is one song where the bridge adds up a playlist" {
    var bench: Bench = .{};
    defer bench.deinit();
    // As recorded on 2026-12-25: 1:50 into the song, and 5:52 by the bridge.
    try bench.tell(plasma, .{ .title = "太原有没有森林", .artist = "柳爽", .position = 352_693, .length = 472_275, .process = 1 }, 0);
    try bench.tell(chrome, .{ .title = "太原有沒有森林 | YouTube Music", .position = 110_013, .length = 416_950 }, 0);
    try bench.expect("太原有没有森林", 110_013, 416_950, 0);
}

test "a pause in Chrome neither changes the song nor moves the position" {
    var bench: Bench = .{};
    defer bench.deinit();
    // YouTube Music as recorded on 2026-12-25, with the title in either script.
    const named: Bench.Told = .{ .title = "太原有没有森林", .artist = "柳爽", .length = 417_000, .process = 1 };
    const page = "太原有沒有森林 | YouTube Music";
    var bridge = named;
    bridge.position = 81_544;
    try bench.tell(chrome, .{ .title = page, .position = 83_899, .length = 416_950 }, 0);
    try bench.tell(plasma, bridge, 0);
    var now: Ms = 0;
    for (0..7) |round| {
        const place = bridge.position + 100;
        const wrong: Ms = @intCast(round * 483);
        // Chrome pauses and goes on 0.2 s before the bridge, and names the page meanwhile.
        bench.tracker.announce(bench.tracker.find(chrome).?, .{ .status = .paused }, now + 100);
        try bench.tell(chrome, .{ .title = "聆聽喜愛的歌曲和專輯 | YouTube Music", .position = place + wrong, .length = 416_950, .status = .paused }, now + 110);
        try bench.expect(named.title, place + 10, 416_950, now + 110);
        bridge.position = place;
        bridge.status = .paused;
        try bench.tell(plasma, bridge, now + 300);
        try bench.expect(named.title, place, 416_950, now + 500);
        bench.tracker.announce(bench.tracker.find(chrome).?, .{ .status = .playing }, now + 583);
        try bench.expect(named.title, place, 416_950, now + 600);
        bridge.status = .playing;
        try bench.tell(plasma, bridge, now + 783);
        try bench.tell(chrome, .{ .title = page, .position = place + wrong + 683, .length = 416_950 }, now + 783);
        try bench.expect(named.title, place + 500, 416_950, now + 1283);
        bridge.position = place + 500;
        now += 1283;
    }
}

test "Chrome alone that names the page while paused starts no other song" {
    var bench: Bench = .{};
    defer bench.deinit();
    // Started while paused: the song's title is taken once it plays.
    try bench.tell(chrome, .{ .title = "YouTube Music", .position = 1000, .length = 180_000, .status = .paused }, 0);
    try bench.tell(chrome, .{ .title = "a | YouTube Music", .position = 1000, .length = 180_000 }, 100);
    try bench.expect("a | YouTube Music", 1000, 180_000, 100);
    try bench.tell(chrome, .{ .title = "YouTube Music", .position = 2000, .length = 180_000, .status = .paused }, 1100);
    try bench.expect("a | YouTube Music", 2000, 180_000, 5000);
    try bench.tell(chrome, .{ .title = "YouTube Music", .position = 2000, .length = 180_000 }, 6100);
    try bench.tell(chrome, .{ .title = "a | YouTube Music", .position = 7400, .length = 180_000 }, 6500);
    try bench.expect("a | YouTube Music", 2400, 180_000, 6500);
    // Another song chosen while paused has another length.
    try bench.tell(chrome, .{ .title = "b | YouTube Music", .position = 0, .length = 200_000, .status = .paused }, 7000);
    try bench.expect("b | YouTube Music", 0, 200_000, 7000);
}

test "the bridge may leave while Chrome names the page" {
    var bench: Bench = .{};
    defer bench.deinit();
    try bench.tell(plasma, .{ .title = "a", .artist = "x", .position = 50_000, .length = 180_000, .process = 1 }, 0);
    try bench.tell(chrome, .{ .title = "a | YouTube Music", .position = 50_000, .length = 180_000 }, 0);
    try bench.tell(chrome, .{ .title = "YouTube Music", .position = 50_000, .length = 180_000, .status = .paused }, 0);
    try bench.tracker.remove(plasma);
    try bench.tell(chrome, .{ .title = "YouTube Music", .position = 50_000, .length = 180_000 }, 5000);
    try bench.expect("a", 50_000, 180_000, 5000);
    try bench.tell(chrome, .{ .title = "a | YouTube Music", .position = 55_400, .length = 180_000 }, 5400);
    try bench.expect("a", 50_400, 180_000, 5400);
}

test "a song of the same length chosen while paused is another one, by its artist" {
    var bench: Bench = .{};
    defer bench.deinit();
    try bench.tell(chrome, .{ .title = "a", .artist = "x", .position = 9000, .length = 180_000 }, 0);
    try bench.tell(chrome, .{ .title = "b", .artist = "y", .position = 0, .length = 180_000, .status = .paused }, 1000);
    try bench.expect("b", 0, 180_000, 1000);
}

test "a title in the other script keeps the song after the bridge has left" {
    var bench: Bench = .{};
    defer bench.deinit();
    const page = "太原有沒有森林 | YouTube Music";
    try bench.tell(plasma, .{ .title = "太原有没有森林", .artist = "柳爽", .position = 50_000, .length = 417_000, .process = 1 }, 0);
    try bench.tell(chrome, .{ .title = page, .position = 50_000, .length = 416_950 }, 0);
    try bench.tell(chrome, .{ .title = "YouTube Music", .position = 50_000, .length = 416_950, .status = .paused }, 0);
    try bench.tracker.remove(plasma);
    try bench.tell(chrome, .{ .title = "YouTube Music", .position = 50_000, .length = 416_950 }, 5000);
    try bench.tell(chrome, .{ .title = page, .position = 55_400, .length = 416_950 }, 5400);
    try bench.expect("太原有没有森林", 50_400, 416_950, 5400);
}

test "of two browsers with the song the one of the bridge's process counts" {
    var bench: Bench = .{};
    defer bench.deinit();
    const second = selection.prefix ++ "chromium.instance2";
    try bench.tell(plasma, .{ .title = "a", .position = 20_000, .length = 380_000, .process = 1 }, 0);
    try bench.tell(second, .{ .title = "a", .position = 90_000, .length = 180_000 }, 0);
    try bench.tell(chrome, .{ .title = "a", .position = 21_000, .length = 180_000 }, 0);
    try bench.expect("a", 21_000, 180_000, 0);
    // Not even when its own is on another song.
    try bench.tell(chrome, .{ .title = "b", .position = 1000, .length = 100_000 }, 100);
    try bench.expect("a", 20_100, 180_000, 100);
}

test "by process, lengths a second apart are one song and any further apart are not" {
    // The length believed is the browser's once it is paired.
    for ([_]struct { Ms, Ms }{ .{ 201_000, 201_000 }, .{ 201_001, 200_000 } }) |case| {
        const length, const believed = case;
        var bench: Bench = .{};
        defer bench.deinit();
        // Titles that differ leave the process and the length to tell.
        try bench.tell(plasma, .{ .title = "a", .length = 200_000, .process = 1 }, 0);
        try bench.tell(chrome, .{ .title = "page", .length = length }, 0);
        try std.testing.expectEqual(believed, bench.tracker.followed().?.believed().duration);
    }
}

test "a browser is not paired until it has told a position" {
    var bench: Bench = .{};
    defer bench.deinit();
    try bench.tell(plasma, .{ .title = "a", .position = 900_000 }, 0);
    try bench.tracker.apply(try bench.tracker.add(chrome), .{ .status = .playing, .track = .{ .title = "a" } }, 0);
    try std.testing.expectEqualStrings(plasma, bench.tracker.timing().?.name);
    try bench.tell(chrome, .{ .title = "a", .position = 1000 }, 500);
    try std.testing.expectEqualStrings(chrome, bench.tracker.timing().?.name);
}

test "in a playlist the bridge adds up, a pause under the page's title keeps the browser counting" {
    var bench: Bench = .{};
    defer bench.deinit();
    try bench.tell(plasma, .{ .title = "b", .position = 250_000, .length = 380_000, .process = 1 }, 0);
    try bench.tell(chrome, .{ .title = "b | YouTube Music", .position = 50_000, .length = 180_000 }, 0);
    try bench.expect("b", 50_000, 180_000, 0);
    try bench.tell(chrome, .{ .title = "YouTube Music", .position = 51_000, .length = 180_000, .status = .paused }, 1000);
    try bench.expect("b", 51_000, 180_000, 2000);
    bench.tracker.announce(bench.tracker.find(plasma).?, .{ .status = .paused }, 1200);
    bench.tracker.announce(bench.tracker.find(chrome).?, .{ .status = .playing }, 6000);
    try bench.expect("b", 51_000, 180_000, 6000);
    // Its own title is back, and the pause of five seconds counted as playback.
    try bench.tell(chrome, .{ .title = "b | YouTube Music", .position = 56_400, .length = 180_000 }, 6400);
    try bench.expect("b", 51_400, 180_000, 6400);
    // Another tab of another length is another song.
    try bench.tell(chrome, .{ .title = "news", .position = 100, .length = 90_000 }, 7000);
    try std.testing.expectEqualStrings(chrome, bench.tracker.followed().?.name);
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
