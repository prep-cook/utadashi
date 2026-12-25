//! What a track is searched for with, each rule beside the nearest title it must leave alone.

const std = @import("std");
const types = @import("types");
const match = @import("match.zig");

const expectEqual = std.testing.expectEqual;

fn expectQueries(track: types.Track, want: []const []const u8) !void {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const got = try match.queries(state.allocator(), track);
    errdefer for (got) |query| std.debug.print("query '{s}'\n", .{query.text});
    try expectEqual(want.len, got.len);
    for (want, got) |expected, actual| try std.testing.expectEqualStrings(expected, actual.text);
}

test "queries say the title and the artist, then the same in Simplified" {
    try expectQueries(.{ .title = "晴天", .artist = "周杰倫" }, &.{ "晴天 周杰倫", "晴天 周杰伦" });
    try expectQueries(.{ .title = "Yellow", .artist = "Coldplay - Topic" }, &.{"Yellow Coldplay"});
    try expectQueries(.{ .title = "告白氣球", .artist = "ABC Music Channel" }, &.{ "告白氣球", "告白气球" });
    try expectQueries(.{ .title = "周杰倫 晴天", .artist = "周杰倫" }, &.{ "周杰倫 晴天", "周杰伦 晴天" });
}

test "queries keep the song and the performers apart, with the versions bracketed on the song" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const got = try match.queries(state.allocator(), .{ .title = "晴天 (Live)", .artist = "周杰倫 / Jay Chou - Topic", .duration = 9 });
    try std.testing.expectEqualStrings("晴天 Live 周杰倫 / Jay Chou", got[0].text);
    try std.testing.expectEqualStrings("晴天 (Live)", got[0].title);
    try expectEqual(9, got[1].duration);
    for ([_][]const []const u8{ &.{ "周杰倫", "Jay Chou" }, &.{ "周杰伦", "Jay Chou" } }, got) |want, query| {
        try expectEqual(want.len, query.artists.len);
        for (want, query.artists) |expected, actual| try std.testing.expectEqualStrings(expected, actual);
    }
}

test "queries drop upload noise and keep the version" {
    try expectQueries(
        .{ .title = "【HD】周杰倫 - 晴天 (Live) [官方MV][歌詞字幕]" },
        &.{ "周杰倫 晴天 Live", "周杰伦 晴天 Live" },
    );
    try expectQueries(.{ .title = "汪峰《春天里》高清MV", .artist = "Feng Wang" }, &.{"春天里 汪峰"});
    try expectQueries(.{ .title = "Drake - Janice STFU", .artist = "Drake" }, &.{"Janice STFU Drake"});
    try expectQueries(
        .{ .title = "李春花 - 公子向北走『願你三冬暖』【動態歌詞Lyrics】", .artist = "Nora MusicChannel" },
        &.{"李春花 公子向北走"},
    );
    // A quotation before the other parts is the song, not a line of it.
    try expectQueries(
        .{ .title = "“Golden” Official Lyric Video | KPop Demon Hunters" },
        &.{"Golden KPop Demon Hunters"},
    );
    // A part that only says "Live" does not make the quotation after it a lyric line.
    try expectQueries(.{ .title = "ピノキオピー - LIVE “MIMIC”", .artist = "ピノキオピー" }, &.{"MIMIC LIVE ピノキオピー"});
    try expectQueries(.{ .title = "" }, &.{});
}

test "a bracketed version label is no song name and stays in the query" {
    for ([_][]const u8{ "【Live】周杰倫 - 稻香", "周杰倫 - 稻香 [Live]", "周杰倫 - 稻香 - Live" }) |title| {
        try expectQueries(.{ .title = title, .artist = "周杰倫" }, &.{ "稻香 Live 周杰倫", "稻香 Live 周杰伦" });
    }
    try expectQueries(.{ .title = "Lemon [Instrumental]", .artist = "米津玄師" }, &.{ "Lemon Instrumental 米津玄師", "Lemon Instrumental 米津玄师" });
    try expectQueries(.{ .title = "優里 - ドライフラワー / THE FIRST TAKE", .artist = "THE FIRST TAKE" }, &.{ "優里 ドライフラワー THE FIRST TAKE", "优里 ドライフラワー THE FIRST TAKE" });
}

test "a query has one name of the song and one of the singer, and Simplified goes before Latin" {
    try expectQueries(
        .{ .title = "周杰倫 Jay Chou【晴天 Sunny Day】-Official Music Video", .artist = "周杰倫 Jay Chou" },
        &.{ "晴天 周杰倫", "晴天 周杰伦" },
    );
    try expectQueries(
        .{ .title = "周杰倫 Jay Chou【珊瑚海 Coral Sea (feat. 梁心頤 Lara)】-Official Music Video", .artist = "周杰倫 Jay Chou" },
        &.{ "珊瑚海 周杰倫", "珊瑚海 周杰伦" },
    );
    try expectQueries(.{ .title = "米津玄師  Kenshi Yonezu  - Lemon", .artist = "Kenshi Yonezu  米津玄師" }, &.{ "Lemon 米津玄師", "Lemon 米津玄师" });
    // Nothing to simplify: the other names.
    try expectQueries(.{ .title = "BLACKPINK - ‘뚜두뚜두 (DDU-DU DDU-DU)’ M/V", .artist = "BLACKPINK" }, &.{ "뚜두뚜두 BLACKPINK", "DDU-DU DDU-DU BLACKPINK" });
    // A word that runs through both scripts, a number, and a version are not a second name.
    try expectQueries(.{ .title = "八神純子「黄昏のBAY CITY」", .artist = "八神純子" }, &.{ "黄昏のBAY CITY 八神純子", "黄昏のBAY CITY 八神纯子" });
    try expectQueries(.{ .title = "周杰倫「晴天 2」", .artist = "周杰倫" }, &.{ "晴天 2 周杰倫", "晴天 2 周杰伦" });
    try expectQueries(.{ .title = "周杰倫「稻香 Live」", .artist = "周杰倫" }, &.{ "稻香 Live 周杰倫", "稻香 Live 周杰伦" });
    // The words may be a singer and a song.
    try expectQueries(.{ .title = "米津玄师 Lemon" }, &.{"米津玄师 Lemon"});
}

test "a title that names the singer goes before an uploader's name" {
    try expectQueries(.{ .title = "周杰倫【葉惠美】01-以父之名", .artist = "Vylette Lu" }, &.{ "以父之名 周杰倫", "以父之名 周杰伦" });
    try expectQueries(.{ .title = "周杰倫《葉惠美》專輯_01. 以父之名 [動態歌詞]", .artist = "Vylette Lu" }, &.{ "以父之名 周杰倫", "以父之名 周杰伦" });
    try expectQueries(.{ .title = "宋冬野   05 斑馬，斑馬", .artist = "Gariber" }, &.{ "斑馬，斑馬 宋冬野", "斑马，斑马 宋冬野" });
    try expectQueries(
        .{ .title = "G.E.M.【光年之外 LIGHT YEARS AWAY 】MV (電影《太空潛航者 Passengers》中文主題曲) [HD] 鄧紫棋", .artist = "GEMblog" },
        &.{ "光年之外 G.E.M.", "LIGHT YEARS AWAY G.E.M." },
    );
    // The artist field is in the title, or nothing stands before the song.
    try expectQueries(.{ .title = "Collage 珂拉琪「葬予規路火烌猶在」", .artist = "珂拉琪" }, &.{ "葬予規路火烌猶在 珂拉琪", "葬予规路火烌犹在 珂拉琪" });
    try expectQueries(.{ .title = "【春天里】汪峰", .artist = "Feng Wang" }, &.{"春天里 Feng Wang"});
}

test "a query has joined artists apart and a VEVO channel's name in words" {
    try expectQueries(.{ .title = "ミュージックミュージック", .artist = "とあ和初音ミク" }, &.{"ミュージックミュージック とあ / 初音ミク"});
    try expectQueries(.{ .title = "千本桜", .artist = "和楽器バンド" }, &.{"千本桜 和楽器バンド"});
    try expectQueries(.{ .title = "Luis Fonsi - Despacito ft. Daddy Yankee", .artist = "LuisFonsiVEVO" }, &.{"Despacito Luis Fonsi"});
    try expectQueries(.{ .title = "Counting Stars", .artist = "OneRepublic" }, &.{"Counting Stars OneRepublic"});
}

test "a number is a word of the name beside it, in no script of its own" {
    try expectQueries(.{ .title = "In Da Club", .artist = "50 Cent" }, &.{"In Da Club 50 Cent"});
    try expectQueries(.{ .title = "Green Day - 21 Guns", .artist = "Green Day" }, &.{"21 Guns Green Day"});
    // Two names still come apart, the number with the one it stands before.
    try expectQueries(.{ .title = "Lemon", .artist = "7 rings 米津玄師" }, &.{ "Lemon 米津玄師", "Lemon 米津玄师" });
}

test "a translation in square brackets leaves the artist field its singer" {
    try expectQueries(.{ .title = "밤편지 [Through the Night]", .artist = "IU" }, &.{"Through the Night IU"});
    // The same script, or another bracket: a singer and a song.
    try expectQueries(.{ .title = "周杰倫 [晴天]", .artist = "Vylette Lu" }, &.{ "晴天 周杰倫", "晴天 周杰伦" });
    try expectQueries(.{ .title = "周杰倫【Mojito】", .artist = "Vylette Lu" }, &.{ "Mojito 周杰倫", "Mojito 周杰伦" });
}

test "a quotation after a numbered song is a line of it" {
    try expectQueries(.{ .title = "周杰倫 - 03. 晴天『故事的小黃花』", .artist = "周杰倫" }, &.{ "晴天 周杰倫", "晴天 周杰伦" });
    try expectQueries(.{ .title = "03. 晴天『故事的小黃花』", .artist = "周杰倫" }, &.{ "晴天 周杰倫", "晴天 周杰伦" });
    // "《》" names a work: the words before it may be the singer's.
    try expectQueries(.{ .title = "01. 周杰倫《晴天》", .artist = "Vylette Lu" }, &.{ "晴天 周杰倫", "晴天 周杰伦" });
    try expectQueries(.{ .title = "周杰倫 - 03.『晴天』", .artist = "周杰倫" }, &.{ "晴天 周杰倫", "晴天 周杰伦" });
}

test "a number with a zero and a space alone may be the song's own" {
    try expectQueries(.{ .title = "03 Bonnie & Clyde", .artist = "JAY-Z" }, &.{"03 Bonnie & Clyde JAY-Z"});
}
