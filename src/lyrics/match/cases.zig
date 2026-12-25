//! What matching has to get right: each thing accepted, next to the nearest thing refused.

const std = @import("std");
const types = @import("types");
const match = @import("match.zig");

const expectEqual = std.testing.expectEqual;
const Confidence = match.Confidence;

const Case = struct {
    /// What the player says.
    title: []const u8,
    artist: []const u8 = "",
    ms: ?types.Ms = null,
    /// What the provider offers.
    found: []const u8,
    by: []const u8 = "",
    length: ?types.Ms = null,
    aliases: []const []const u8 = &.{},
    want: ?Confidence,
};

fn run(cases: []const Case) !void {
    const gpa = std.testing.allocator;
    var failed = false;
    for (cases) |case| {
        const choices = try match.rank(gpa, .{ .title = case.title, .artist = case.artist, .duration = case.ms }, &.{.{
            .song = .{ .provider = .netease, .id = "1" },
            .title = case.found,
            .artist = case.by,
            .duration = case.length,
            .aliases = case.aliases,
        }});
        defer gpa.free(choices);
        const got: ?Confidence = if (choices.len == 0) null else choices[0].confidence;
        if (got == case.want) continue;
        failed = true;
        std.debug.print("'{s}' / '{s}' against '{s}' / '{s}': want {?}, got {?}\n", .{ case.title, case.artist, case.found, case.by, case.want, got });
    }
    if (failed) return error.TestUnexpectedResult;
}

const Offer = struct { title: []const u8, by: []const u8, length: ?types.Ms = null };

/// The candidates accepted for `track`, best first, as indexes into `offers`.
fn expectOrder(track: types.Track, offers: []const Offer, want: []const usize) !void {
    const gpa = std.testing.allocator;
    const found = try gpa.alloc(types.Candidate, offers.len);
    defer gpa.free(found);
    for (found, offers) |*candidate, offer| candidate.* = .{
        .song = .{ .provider = .netease, .id = "1" },
        .title = offer.title,
        .artist = offer.by,
        .duration = offer.length,
    };
    const choices = try match.rank(gpa, track, found);
    defer gpa.free(choices);
    errdefer {
        std.debug.print("'{s}' / '{s}' chose", .{ track.title, track.artist });
        for (choices) |choice| std.debug.print(" '{s}' / '{s}' ({t});", .{ offers[choice.index].title, offers[choice.index].by, choice.confidence });
        std.debug.print("\n", .{});
    }
    try expectEqual(want.len, choices.len);
    for (want, choices) |index, choice| try expectEqual(index, choice.index);
}

test "title and performer must both agree" {
    try run(&.{
        .{ .title = "晴天", .artist = "周杰倫", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "晴天", .artist = "周杰倫", .found = "阴天", .by = "周杰伦", .want = null },
        .{ .title = "晴天", .artist = "林宥嘉", .found = "晴天", .by = "周杰伦", .want = null },
        .{ .title = "晴天", .artist = "周杰倫", .found = "晴天", .by = "", .want = .low },
    });
}

test "script, width, case and accents do not matter" {
    try run(&.{
        .{ .title = "愛情轉移", .artist = "陳奕迅", .found = "爱情转移", .by = "陈奕迅", .want = .high },
        .{ .title = "Ｄéｊà　ＶＵ", .artist = "BEYONCÉ", .found = "deja vu", .by = "Beyonce", .want = .high },
        .{ .title = "De\u{301}ja\u{300} Vu", .artist = "Beyonce", .found = "Déjà Vu", .by = "Beyonce", .want = .high },
        .{ .title = "NGẪU HỨNG", .artist = "Hoaprox", .found = "Ngau Hung", .by = "Hoaprox", .want = .high },
        .{ .title = "ﾊﾟﾌﾟﾘｶ", .artist = "Foorin", .found = "パプリカ", .by = "Foorin", .want = .high },
        .{ .title = "ハフリカ", .artist = "Foorin", .found = "パプリカ", .by = "Foorin", .want = null },
        .{ .title = "ｳﾞｪﾙ", .artist = "Ado", .found = "ヴェル", .by = "Ado", .want = .high },
        .{ .title = "がっこう", .artist = "Ado", .found = "かっこう", .by = "Ado", .want = null },
    });
}

test "a version on one side only is another song" {
    const marked = [_][]const u8{
        "晴天 (Live)",
        "晴天（现场版）",
        "晴天 Live版",
        "晴天 - 演唱會",
        "晴天 【ライブ】",
        "晴天 (Remix)",
        "晴天 (DJ版)",
        "晴天 翻唱",
        "晴天 cover",
        "晴天 歌ってみた。",
        "晴天 (伴奏版)",
        "晴天 [Instrumental]",
        "晴天（钢琴版）",
        "晴天 (Karaoke)",
        "晴天 (Acoustic)",
        "晴天 (原聲版)",
        "晴天（彈唱版）",
        "晴天 (Sped Up)",
        "晴天 - Slowed+Reverb",
        "晴天 (加速版)",
        "晴天 (TV Size)",
        "晴天 (Demo)",
        "晴天 (Radio Edit)",
        "晴天 (Extended)",
        "晴天 (抒情版)",
        "晴天 (粤语版)",
        "晴天 (Taylor's Version)",
        "晴天 / バーチャル・シンガーver.",
    };
    for (marked) |title| {
        try run(&.{
            .{ .title = title, .artist = "周杰伦", .found = "晴天", .by = "周杰伦", .want = null },
            .{ .title = "晴天", .artist = "周杰伦", .found = title, .by = "周杰伦", .want = null },
            .{ .title = title, .artist = "周杰伦", .found = title, .by = "周杰伦", .want = .high },
        });
    }
}

test "one version is one version in any language" {
    try run(&.{
        .{ .title = "晴天 (Live)", .artist = "周杰伦", .found = "晴天 Live版", .by = "周杰伦", .want = .high },
        .{ .title = "晴天 (伴奏)", .artist = "周杰伦", .found = "晴天 (Instrumental)", .by = "周杰伦", .want = .high },
        .{ .title = "晴天 (現場版)", .artist = "周杰伦", .found = "晴天 - Live", .by = "周杰伦", .want = .high },
        .{ .title = "晴天 (TVサイズ)", .artist = "周杰伦", .found = "晴天 (TV Size)", .by = "周杰伦", .want = .high },
        .{ .title = "周杰倫 晴天 LIVE現場版", .found = "晴天 (Live)", .by = "周杰伦", .want = .high },
        .{ .title = "周杰倫 晴天 LIVE現場版", .found = "晴天", .by = "周杰伦", .want = null },
        .{ .title = "周杰倫 - 晴天 (Cover by 某某)", .found = "晴天", .by = "周杰伦", .want = null },
    });
}

test "a pressing is not a version" {
    try run(&.{
        .{ .title = "晴天 (Remastered)", .artist = "周杰伦", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "晴天 (唱片版)", .artist = "周杰伦", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "Yesterday", .artist = "The Beatles", .found = "Yesterday - Remastered 2009", .by = "The Beatles", .want = .high },
        .{ .title = "Yesterday", .artist = "The Beatles", .found = "Yesterday - 2009 Remaster", .by = "The Beatles", .want = .high },
        .{ .title = "Yesterday", .artist = "The Beatles", .found = "Yesterday - 2009", .by = "The Beatles", .want = null },
        .{ .title = "Zoo", .artist = "Shakira", .found = "Zoo - From \"Zootopia 2\"", .by = "Shakira", .want = .high },
        .{ .title = "Zoo", .artist = "Shakira", .found = "Zoo - Tokyo", .by = "Shakira", .want = null },
    });
}

test "a version word in the name itself belongs to it" {
    try run(&.{
        .{ .title = "Live", .artist = "Daughter", .found = "Live", .by = "Daughter", .want = .high },
        .{ .title = "Live and Learn", .artist = "Crush 40", .found = "Live and Learn", .by = "Crush 40", .want = .high },
        .{ .title = "Live and Learn", .artist = "Crush 40", .found = "Live and Learn (Live)", .by = "Crush 40", .want = null },
        .{ .title = "Long Live", .artist = "Taylor Swift", .found = "Long Live", .by = "Taylor Swift", .want = .high },
        .{ .title = "Long Live", .artist = "Taylor Swift", .found = "Long", .by = "Taylor Swift", .want = null },
        .{ .title = "Cover Me", .artist = "Stray Kids", .found = "Cover Me", .by = "Stray Kids", .want = .high },
        .{ .title = "Alive", .artist = "Sia", .found = "Alive", .by = "Sia", .want = .high },
        .{ .title = "Lightning Crashes", .artist = "Live", .found = "Lightning Crashes", .by = "Live", .want = .high },
        .{ .title = "Live - Lightning Crashes", .artist = "Live", .found = "Lightning Crashes", .by = "Live", .want = .high },
    });
}

test "two versions of one kind with different names conflict" {
    for ([_][3][]const u8{
        .{ "Anti-Hero (ILLENIUM Remix)", "Anti-Hero (Kungs Remix)", "Taylor Swift" },
        .{ "十年（粵語版）", "十年（國語版）", "陳奕迅" },
        .{ "アイドル (English Version)", "アイドル (Japanese Version)", "YOASOBI" },
        .{ "晴天 (Live at Taipei)", "晴天 (Live at Hong Kong)", "周杰倫" },
    }) |case| {
        try expectOrder(.{ .title = case[0], .artist = case[2], .duration = 207_000 }, &.{
            .{ .title = case[1], .by = case[2], .length = 207_000 },
            .{ .title = case[0], .by = case[2], .length = 208_000 },
        }, &.{1});
    }
}

test "a plain marker against a named one is a weak match" {
    try run(&.{
        .{ .title = "晴天 (Live)", .artist = "周杰伦", .found = "晴天 (Live at Taipei)", .by = "周杰伦", .want = .low },
        .{ .title = "晴天 (Live at Taipei)", .artist = "周杰伦", .found = "晴天 (Live)", .by = "周杰伦", .want = .low },
        .{ .title = "晴天 (Live at Taipei)", .artist = "周杰伦", .found = "晴天 - Live in Taipei", .by = "周杰伦", .want = .high },
        .{ .title = "晴天 (粵語版)", .artist = "周杰伦", .found = "晴天 (Cantonese Ver.)", .by = "周杰伦", .want = .high },
        .{ .title = "晴天 (Official Live Video)", .artist = "周杰伦", .found = "晴天 (ライブ)", .by = "周杰伦", .want = .high },
    });
    // The exact one first, though the other has the nearer length.
    try expectOrder(.{ .title = "晴天 (Live)", .artist = "周杰伦", .duration = 270_000 }, &.{
        .{ .title = "晴天 (Live at Taipei)", .by = "周杰伦", .length = 270_000 },
        .{ .title = "晴天 (現場版)", .by = "周杰伦", .length = 271_000 },
    }, &.{ 1, 0 });
    // Also where the lengths make both weak.
    try expectOrder(.{ .title = "晴天 (Live)", .artist = "周杰伦", .duration = 270_000 }, &.{
        .{ .title = "晴天 (Live at Taipei)", .by = "周杰伦", .length = 270_000 },
        .{ .title = "晴天 (現場版)", .by = "周杰伦", .length = 281_000 },
    }, &.{ 1, 0 });
}

test "the words of a name are not a version" {
    try expectOrder(.{ .title = "Long Live (Live)", .artist = "Taylor Swift", .duration = 317_000 }, &.{
        .{ .title = "Long Live", .by = "Taylor Swift", .length = 317_000 },
        .{ .title = "Long Live (Live)", .by = "Taylor Swift", .length = 318_000 },
    }, &.{1});
    try expectOrder(.{ .title = "Lightning Crashes (Live)", .artist = "Live", .duration = 325_000 }, &.{
        .{ .title = "Lightning Crashes", .by = "Live", .length = 325_000 },
        .{ .title = "Lightning Crashes (Live)", .by = "Live", .length = 326_000 },
    }, &.{1});
    try run(&.{
        // The version is no mention of the band.
        .{ .title = "Lightning Crashes (Live)", .artist = "Throwing Copper", .found = "Lightning Crashes (Live)", .by = "Live", .want = null },
    });
}

test "more names for no vocals" {
    for ([_][]const u8{ "稻香 (無人聲)", "稻香 (Backing Track)" }) |title| {
        try expectOrder(.{ .title = title, .artist = "周杰伦" }, &.{
            .{ .title = "稻香", .by = "周杰伦" },
            .{ .title = "稻香 (伴奏)", .by = "周杰伦" },
        }, &.{1});
    }
}

test "a FIRST TAKE performance is its own recording" {
    try expectOrder(.{ .title = "優里 - ドライフラワー / THE FIRST TAKE", .artist = "THE FIRST TAKE", .duration = 291_000 }, &.{
        .{ .title = "ドライフラワー", .by = "優里", .length = 285_000 },
        .{ .title = "ドライフラワー (Live)", .by = "優里", .length = 291_000 },
        .{ .title = "ドライフラワー - From THE FIRST TAKE", .by = "優里", .length = 292_000 },
    }, &.{2});
}

test "the original singer of a credit is not the performer" {
    for ([_][]const u8{ "吻别 (原唱：張學友)", "吻别 (翻自 張學友)" }) |title| {
        const found: []const u8 = if (std.mem.find(u8, title, "翻自") == null) "吻别" else "吻别 (翻唱)";
        try expectOrder(.{ .title = title, .artist = "周深", .duration = 305_000 }, &.{
            .{ .title = found, .by = "张学友", .length = 305_000 },
            .{ .title = found, .by = "周深", .length = 306_000 },
        }, &.{1});
    }
}

test "conflicting guests are refused and all the performers go first" {
    try expectOrder(.{ .title = "Despacito (Remix)", .artist = "Luis Fonsi, Daddy Yankee, Justin Bieber", .duration = 229_000 }, &.{
        .{ .title = "Despacito (Remix)", .by = "Luis Fonsi, Daddy Yankee, Major Lazer", .length = 229_000 },
        .{ .title = "Despacito (Remix)", .by = "Luis Fonsi", .length = 229_000 },
        .{ .title = "Despacito (Remix)", .by = "Justin Bieber, Luis Fonsi, Daddy Yankee", .length = 230_000 },
    }, &.{ 2, 1 });
    // Guests credited in the titles count as well.
    try expectOrder(.{ .title = "Despacito (feat. Justin Bieber)", .artist = "Luis Fonsi" }, &.{
        .{ .title = "Despacito (feat. Major Lazer)", .by = "Luis Fonsi" },
        .{ .title = "Despacito", .by = "Luis Fonsi" },
        .{ .title = "Despacito (feat. Justin Bieber)", .by = "Luis Fonsi" },
    }, &.{ 2, 1 });
}

test "another name of a performer is no guest" {
    for ([_][]const u8{ "周杰倫 / Jay Chou", "周杰倫 Jay Chou" }) |by| {
        try run(&.{.{ .title = "千里之外", .artist = by, .found = "千里之外", .by = "周杰伦, 费玉清", .want = .high }});
    }
}

test "an uploader nobody knows is no guest" {
    try run(&.{
        .{ .title = "晴天 (feat. 温岚)", .artist = "阿明", .found = "晴天", .by = "周杰伦, 温岚, 杨瑞代", .want = .high },
    });
}

test "a performer the candidate has another instead of makes it weak" {
    try run(&.{
        // Nobody the player names was found, so there is no line-up to conflict with.
        .{ .title = "周杰倫 - 晴天 feat. 温岚", .artist = "某某頻道", .found = "晴天", .by = "周杰伦, 费玉清", .want = .low },
        .{ .title = "Despacito", .artist = "Luis Fonsi, Justin Bieber", .found = "Despacito", .by = "Luis Fonsi, 某某", .want = .low },
        // A list that only leaves one out is the same recording.
        .{ .title = "Despacito", .artist = "Luis Fonsi, Justin Bieber", .found = "Despacito", .by = "Luis Fonsi", .want = .high },
    });
}

test "one letter is no alias" {
    try expectOrder(.{ .title = "千本桜", .artist = "黒うさP", .duration = 244_000 }, &.{
        .{ .title = "千本桜", .by = "みきとP", .length = 244_000 },
        .{ .title = "千本桜", .by = "黒うさP", .length = 245_000 },
    }, &.{1});
}

test "a different length lowers confidence" {
    try run(&.{
        .{ .title = "晴天", .artist = "周杰伦", .ms = 270_000, .found = "晴天", .by = "周杰伦", .length = 262_001, .want = .high },
        .{ .title = "晴天", .artist = "周杰伦", .ms = 270_000, .found = "晴天", .by = "周杰伦", .length = 262_000, .want = .low },
        .{ .title = "晴天", .artist = "周杰伦", .ms = 270_000, .found = "晴天", .by = "周杰伦", .length = 240_000, .want = .low },
        .{ .title = "晴天", .artist = "周杰伦", .ms = 270_000, .found = "晴天", .by = "周杰伦", .length = 239_999, .want = null },
        .{ .title = "晴天", .artist = "周杰伦", .ms = 270_000, .found = "晴天", .by = "周杰伦", .length = 250_000, .want = .low },
        .{ .title = "晴天", .artist = "周杰伦", .ms = 270_000, .found = "晴天", .by = "周杰伦", .want = .high },
    });
}

test "a length far off is another recording" {
    try run(&.{
        // Seen live: same title and performer, far too short.
        .{ .title = "晴天", .artist = "周杰伦", .ms = 270_000, .found = "晴天", .by = "周杰伦", .length = 112_000, .want = null },
        .{ .title = "晴天", .artist = "周杰伦", .ms = 235_000, .found = "晴天", .by = "周杰伦", .length = 182_000, .want = null },
        .{ .title = "晴天", .artist = "周杰伦", .ms = 280_000, .found = "晴天", .by = "周杰伦", .length = 166_000, .want = null },
        // A music video and the album's song.
        .{ .title = "マリーゴールド", .artist = "あいみょん", .ms = 308_000, .found = "マリーゴールド", .by = "あいみょん", .length = 318_000, .want = .low },
        .{ .title = "Lemon", .artist = "米津玄師", .ms = 275_000, .found = "Lemon", .by = "米津玄師", .length = 256_000, .want = .low },
    });
}

test "without a performer only the whole title counts, and nothing may speak against it" {
    try run(&.{
        .{ .title = "晴天", .found = "晴天", .by = "周杰伦", .want = .low },
        .{ .title = "晴天", .ms = 270_000, .found = "晴天", .by = "周杰伦", .length = 200_000, .want = null },
        .{ .title = "告白氣球 歌詞版", .artist = "ABC Music Channel", .found = "告白气球", .by = "周杰伦", .want = .low },
        .{ .title = "告白氣球 歌詞版", .artist = "五月天", .found = "告白气球", .by = "周杰伦", .want = null },
        .{ .title = "陳一發兒 - 童話鎮", .artist = "ABC Music Channel", .found = "童话镇", .by = "暗杠", .want = null },
        .{ .title = "陳一發兒 - 童話鎮", .artist = "ABC Music Channel", .found = "童话镇", .by = "陈一发儿", .want = .high },
    });
}

test "a video title names the performer and the song" {
    try run(&.{
        .{ .title = "【HD】周杰倫 - 晴天 [官方MV][歌詞字幕]", .artist = "XX Music", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "【HD】周杰倫 - 晴天 [官方MV][歌詞字幕]", .artist = "XX Music", .found = "晴天", .by = "刘瑞琦", .want = null },
        .{ .title = "周杰倫 晴天 官方MV", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "周杰倫 晴天 官方MV", .found = "晴天", .by = "林宥嘉", .want = null },
        .{ .title = "汪峰《春天里》高清MV", .artist = "Feng Wang", .found = "春天里", .by = "汪峰", .want = .high },
        .{ .title = "汪峰《春天里》高清MV", .artist = "Feng Wang", .found = "春天里", .by = "旭日阳刚", .want = null },
        .{ .title = "YOASOBI「アイドル」Official Music Video", .artist = "Ayase / YOASOBI", .found = "アイドル", .by = "YOASOBI", .want = .high },
        .{ .title = "米津玄師 - Lemon 歌詞付き", .found = "Lemon", .by = "米津玄師", .want = .high },
        .{ .title = "米津玄師 - Lemon 歌詞付き", .found = "Lem", .by = "米津玄師", .want = null },
        .{ .title = "BTS (방탄소년단) ‘SWIM’ Official MV", .artist = "HYBE LABELS", .found = "SWIM", .by = "BTS", .want = .high },
        .{ .title = "BTS (방탄소년단) ‘SWIM’ Official MV", .artist = "HYBE LABELS", .found = "SWIM", .by = "Chase", .want = null },
        .{ .title = "ILLIT (아일릿) ‘It’s Me’ Official MV", .artist = "HYBE LABELS和ILLIT", .found = "It's Me", .by = "ILLIT", .want = .high },
        .{ .title = "ILLIT (아일릿) ‘It’s Me’ Official MV", .artist = "HYBE LABELS和ILLIT", .found = "It", .by = "ILLIT", .want = null },
        .{ .title = "\"PINKY UP\" MV | KATSEYE", .artist = "KATSEYE", .found = "PINKY UP", .by = "KATSEYE", .want = .high },
        .{ .title = "(3) 周杰倫 - 晴天 - YouTube", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "周杰倫-晴天_哔哩哔哩_bilibili", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "美秀集團 Amazing Show－捲菸 Roll-Cigg【Official Music Video】", .artist = "美秀集團", .found = "卷菸", .by = "美秀集团", .want = .high },
    });
}

test "a vertical video is the same recording" {
    try run(&.{
        .{ .title = "周杰倫 - 晴天 竖屏版", .found = "晴天", .by = "周杰伦", .want = .high },
    });
}

test "lyric videos quote a line beside the song" {
    try run(&.{
        .{ .title = "李春花 - 公子向北走『願你三冬暖 願你春不寒』【動態歌詞Lyrics】♪", .artist = "Nora MusicChannel", .found = "公子向北走", .by = "李春花", .want = .high },
        .{ .title = "Jam - 【七月上】", .artist = "嗅音樂 Chinese Music Channel", .found = "七月上", .by = "Jam", .want = .high },
        .{ .title = "Jam - 【七月上】", .artist = "嗅音樂 Chinese Music Channel", .found = "七月上", .by = "Jim", .want = null },
    });
}

test "a remark in round brackets is not the song" {
    try run(&.{
        .{ .title = "晴天 (電影主題曲)", .found = "晴天", .by = "周杰伦", .want = .low },
        .{ .title = "(Un)Break My Heart", .artist = "Toni Braxton", .found = "Break My Heart", .by = "Toni Braxton", .want = null },
        .{ .title = "Anti-Hero", .artist = "Taylor Swift", .found = "Hero", .by = "Taylor Swift", .want = null },
        .{ .title = "無名的人（電影《雄獅少年》主題曲）", .artist = "毛不易", .found = "无名的人", .by = "毛不易", .want = .high },
        .{ .title = "無名的人（電影《雄獅少年》主題曲）", .artist = "毛不易", .found = "雄狮少年", .by = "毛不易", .want = null },
        .{ .title = "甲乙丙丁 (你我怎麼兩清)", .artist = "李佳薇", .found = "甲乙丙丁", .by = "李佳薇", .want = .high },
        .{ .title = "甲乙丙丁 (你我怎麼兩清伴奏)", .artist = "李佳薇", .found = "甲乙丙丁", .by = "李佳薇", .want = null },
        .{ .title = "(intro)", .artist = "X", .found = "(intro)", .by = "X", .want = .high },
        .{ .title = "(intro)", .artist = "X", .found = "(outro)", .by = "X", .want = null },
    });
}

test "one song in two scripts" {
    try run(&.{
        .{ .title = "螺旋 - RASEN", .artist = "9Lana", .found = "螺旋 - RASEN", .by = "9Lana", .want = .high },
        .{ .title = "螺旋 - RASEN", .artist = "9Lana", .found = "螺旋", .by = "9Lana", .want = .high },
        .{ .title = "晴天 Sunny Day", .artist = "周杰倫", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "唯一 Only One", .artist = "告五人", .found = "Only One", .by = "告五人", .want = .high },
        .{ .title = "晴天 雨天", .artist = "周杰倫", .found = "晴天", .by = "周杰伦", .want = null },
        .{ .title = "Sunny Day 2", .artist = "周杰倫", .found = "Sunny Day", .by = "周杰伦", .want = null },
        .{ .title = "晴天 Sunny Day", .found = "晴天", .by = "周杰伦", .want = null },
        .{ .title = "Me, You and Steve", .artist = "Garfunkel & Oates", .found = "Me", .by = "Garfunkel & Oates", .want = null },
    });
}

test "artist lists agree in any order" {
    try run(&.{
        .{ .title = "四季", .artist = "山田和樹 (Yamada Kazuki)", .found = "四季", .by = "山田", .want = null },
        .{ .title = "DNA", .artist = "BTS (Bangtan Boys)", .found = "DNA", .by = "BTS", .want = .high },
        .{ .title = "Slow Dancing - V", .found = "Slow Dancing", .by = "V", .want = null },
        .{ .title = "小半", .artist = "張碧晨和張震嶽", .found = "小半", .by = "张震岳 / 张碧晨", .want = .high },
        .{ .title = "小半", .artist = "張碧晨和張震嶽", .found = "小半", .by = "陈粒", .want = null },
        .{ .title = "Die With A Smile", .artist = "Lady Gaga, Bruno Mars", .found = "Die With A Smile", .by = "Bruno Mars & Lady Gaga", .want = .high },
        .{ .title = "Stay", .artist = "A and B", .found = "Stay", .by = "B", .want = .high },
        .{ .title = "Stay", .artist = "Andy", .found = "Stay", .by = "Y", .want = null },
        .{ .title = "四季", .artist = "山田和樹", .found = "四季", .by = "山田", .want = null },
        .{ .title = "唯一", .artist = "告五人 Accusefive", .found = "唯一", .by = "告五人", .want = .high },
        .{ .title = "唯一", .artist = "G.E.M.鄧紫棋", .found = "唯一", .by = "邓紫棋", .want = .high },
        .{ .title = "唯一", .artist = "王翊恩（en）", .found = "唯一", .by = "王翊恩", .want = .high },
        .{ .title = "紅", .artist = "X", .found = "紅", .by = "X", .want = .high },
    });
}

test "a group with and without the word for one" {
    try run(&.{
        .{ .title = "花朵", .artist = "貳佰和王餵馬樂隊", .ms = 280_615, .found = "花朵", .by = "贰佰, 王喂马", .length = 280_615, .want = .high },
        .{ .title = "花朵", .artist = "王餵馬", .found = "花朵", .by = "王喂马乐队", .want = .high },
        .{ .title = "花朵", .artist = "貳佰和王餵馬樂隊", .found = "花朵", .by = "贰佰, 犬儒乐队", .want = null },
        .{ .title = "花朵", .artist = "犬儒樂隊", .found = "花朵", .by = "王喂马乐队", .want = null },
        .{ .title = "花朵", .artist = "愛樂團", .found = "花朵", .by = "爱", .want = null },
    });
}

test "a name that holds a separator" {
    try run(&.{
        .{ .title = "Mrs. Robinson", .artist = "Simon & Garfunkel", .found = "Mrs. Robinson", .by = "Simon & Garfunkel", .want = .high },
        .{ .title = "AC/DC - Thunderstruck", .found = "Thunderstruck", .by = "AC/DC", .want = .high },
        .{ .title = "(G)I-DLE - TOMBOY", .found = "TOMBOY", .by = "(G)I-DLE", .want = .high },
        .{ .title = "Jay-Z - Empire", .found = "Empire", .by = "Jay-Z", .want = .high },
        .{ .title = "Queensryche - Silent Lucidity", .found = "Silent Lucidity", .by = "Queen", .want = null },
    });
}

test "a guest is not part of the name" {
    try run(&.{
        .{ .title = "Stay (feat. Justin Bieber)", .artist = "The Kid LAROI", .found = "Stay", .by = "The Kid LAROI", .want = .high },
        .{ .title = "Stay ft. Justin Bieber", .artist = "The Kid LAROI", .found = "Stay", .by = "The Kid LAROI", .want = .high },
        .{ .title = "Stay", .artist = "The Kid LAROI", .found = "Stay feat. Justin Bieber", .by = "The Kid LAROI", .want = .high },
        .{ .title = "Stay Softly", .artist = "The Kid LAROI", .found = "Stay", .by = "The Kid LAROI", .want = null },
        .{ .title = "恋の才能 (合作演出：初音ミク)", .artist = "とあ 和 初音ミク", .found = "恋の才能", .by = "とあ", .want = .high },
        .{ .title = "恋の才能 合作演出：初音ミク", .artist = "とあ", .found = "恋の才能", .by = "とあ", .want = .high },
    });
}

test "a performer whose name sounds like a channel is still one" {
    try run(&.{
        .{ .title = "Avalon", .artist = "Roxy Music", .found = "Avalon", .by = "Roxy Music", .want = .high },
        .{ .title = "Avalon", .artist = "Roxy Music", .found = "Avalon", .by = "Bryan Ferry", .want = .low },
    });
}

test "a letter cut from a name is no guest" {
    try run(&.{
        .{ .title = "K/DA - POP/STARS (ft. Madison Beer)", .artist = "League of Legends", .found = "POP/STARS", .by = "K/DA, Madison Beer", .want = .high },
    });
}

test "what a platform appends to an artist" {
    try run(&.{
        .{ .title = "晴天", .artist = "周杰倫 - Topic", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "Love Story", .artist = "TaylorSwiftVEVO", .found = "Love Story", .by = "Taylor Swift", .want = .high },
        .{ .title = "Love Story", .artist = "TaylorSwiftVEVO", .ms = 200_000, .found = "Love Story", .by = "Indila", .length = 260_000, .want = null },
    });
}

test "noise words can be the name of a song" {
    try run(&.{
        .{ .title = "Audio", .artist = "LSD", .found = "Audio", .by = "LSD", .want = .high },
        .{ .title = "Audio", .artist = "LSD", .found = "Video", .by = "LSD", .want = null },
    });
}

test "another title of the song counts, but not on its own" {
    const flowers = &[_][]const u8{"Life Like Summer Flowers"};
    try run(&.{
        .{ .title = "Life Like Summer Flowers", .artist = "朴樹", .found = "生如夏花", .by = "朴树", .aliases = flowers, .want = .high },
        .{ .title = "Life Like Summer Flowers", .found = "生如夏花", .by = "朴树", .aliases = flowers, .want = null },
        .{ .title = "Life Like Summer Flowers", .artist = "朴樹", .found = "生如夏花", .by = "许巍", .aliases = flowers, .want = null },
        .{ .title = "生如夏花", .artist = "朴樹", .found = "生如夏花", .by = "朴树", .aliases = &.{"生如夏花 (Live)"}, .want = null },
        .{ .title = "生如夏花 (Live)", .artist = "朴樹", .found = "生如夏花", .by = "朴树", .aliases = &.{"Summer Flowers (Live)"}, .want = .high },
    });
}

test "best first: confidence, then album, then length" {
    const gpa = std.testing.allocator;
    const song: types.SongId = .{ .provider = .netease, .id = "1" };
    const found = [_]types.Candidate{
        .{ .song = song, .title = "晴天", .artist = "周杰伦", .duration = 250_000, .album = "葉惠美" },
        .{ .song = song, .title = "晴天", .artist = "周杰伦" },
        .{ .song = song, .title = "晴天", .artist = "周杰伦", .duration = 269_000 },
        .{ .song = song, .title = "晴天 (Live)", .artist = "周杰伦", .duration = 270_000 },
        .{ .song = song, .title = "晴天", .artist = "周杰伦", .duration = 275_000, .album = "葉惠美" },
    };
    const choices = try match.rank(gpa, .{ .title = "晴天", .artist = "周杰倫", .album = "叶惠美", .duration = 270_000 }, &found);
    defer gpa.free(choices);
    var order: [4]usize = undefined;
    try expectEqual(order.len, choices.len);
    for (&order, choices) |*index, choice| index.* = choice.index;
    try expectEqual([4]usize{ 4, 2, 1, 0 }, order);
}

test "a NetEase song page names its song" {
    for ([_][]const u8{
        "https://music.163.com/#/song?id=186016",
        "https://music.163.com/song?userid=1&id=186016",
        "http://music.163.com/song/186016/?userid=1",
        "https://y.music.163.com/m/song?id=186016",
    }) |url| {
        const song = match.exactId(url) orelse return error.TestUnexpectedResult;
        try expectEqual(.netease, song.provider);
        try std.testing.expectEqualStrings("186016", song.id);
    }
    for ([_][]const u8{
        "https://music.163.com/#/playlist?id=186016",
        "https://music.163.com/#/songlist?id=186016",
        "https://music.163.com/song?uid=186016",
        "https://music.163.com/song?id=186016x",
        "https://music.163.com/song/media/outer/url?id=186016",
        "https://music.163.com/song?id=",
        "https://example.com/song?id=186016",
        "https://music.163.com.example.com/song?id=186016",
        "file:///music.163.com/song?id=186016",
    }) |url| {
        try expectEqual(null, match.exactId(url));
    }
}

test "a track number names the song, and a bracket before it the album" {
    try run(&.{
        .{ .title = "周杰倫【葉惠美】01-以父之名", .artist = "Vylette Lu", .ms = 345_021, .found = "以父之名", .by = "周杰伦", .length = 342_000, .want = .high },
        .{ .title = "周杰倫【葉惠美】01-以父之名", .artist = "Vylette Lu", .found = "周杰伦 - 01.以父之名", .by = "周杰伦", .want = .high },
        .{ .title = "周杰倫【葉惠美】01-以父之名", .artist = "Vylette Lu", .found = "叶惠美", .by = "周杰伦", .want = null },
        .{ .title = "周杰倫《葉惠美》專輯_11. 晴天 [動態歌詞]", .artist = "Vylette Lu", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "宋冬野   05 斑馬，斑馬", .artist = "Gariber", .found = "斑马，斑马", .by = "宋冬野", .want = .high },
        .{ .title = "宋冬野   05 斑馬，斑馬", .artist = "Gariber", .found = "斑马斑马", .by = "房东的猫", .want = null },
        .{ .title = "周杰倫 Jay Chou【晴天 Sunny Day】-Official Music Video", .artist = "周杰倫 Jay Chou", .found = "晴天", .by = "周杰伦", .want = .high },
        // Numbers that belong to the name, and a date.
        .{ .title = "Nena 99 Luftballons", .artist = "Nena", .found = "Luftballons", .by = "Nena", .want = null },
        .{ .title = "Blue Monday 12-inch Mix", .artist = "New Order", .found = "inch Mix", .by = "New Order", .want = null },
        .{ .title = "周杰倫 晴天 05 20", .artist = "周杰倫", .found = "20", .by = "周杰伦", .want = null },
    });
}

test "a cover is catalogued under who sings it, and the length tells it from an earlier recording" {
    try run(&.{
        .{ .title = "晩餐歌 / 常闇トワ × 大神ミオ (cover)", .artist = "Towa Ch. 常闇トワ", .ms = 220_021, .found = "晩餐歌", .by = "常闇トワ / 大神ミオ", .length = 220_009, .want = .low },
        .{ .title = "ツギハギスタッカート 歌ってみた。　nameless", .artist = "nameless", .ms = 251_284, .found = "ツギハギスタッカート", .by = "nameless", .length = 248_160, .want = .low },
        .{ .title = "ツギハギスタッカート 歌ってみた。　nameless", .artist = "nameless", .ms = 251_284, .found = "ツギハギスタッカート", .by = "とあ / 初音ミク", .length = 250_359, .want = null },
        .{ .title = "ツギハギスタッカート 歌ってみた。　nameless", .artist = "nameless", .ms = 251_284, .found = "ツギハギスタッカート", .by = "nameless", .length = 243_000, .want = null },
        .{ .title = "ツギハギスタッカート セルフカバー", .artist = "とあ", .ms = 250_000, .found = "ツギハギスタッカート", .by = "とあ", .length = 250_000, .want = null },
        // The title names who sang it first, the artist field who sings.
        .{ .title = "周杰倫 - 晴天 (cover)", .artist = "阿明", .ms = 270_000, .found = "晴天", .by = "周杰伦", .length = 270_000, .want = null },
        .{ .title = "晴天 (伴奏)", .artist = "周杰倫", .ms = 270_000, .found = "晴天", .by = "周杰伦", .length = 270_000, .want = null },
    });
}

test "artists joined in Chinese, and names that hold the joining character" {
    try run(&.{
        .{ .title = "小半", .artist = "張碧晨與張震嶽", .found = "小半", .by = "张震岳", .want = .high },
        .{ .title = "小半", .artist = "陳粒以及張震嶽", .found = "小半", .by = "张震岳", .want = .high },
        .{ .title = "小半", .artist = "與真心樂團", .found = "小半", .by = "真心乐团", .want = null },
        .{ .title = "千本桜", .artist = "和楽器バンド", .found = "千本桜", .by = "楽器バンド", .want = null },
        .{ .title = "古い日記", .artist = "和田アキ子", .found = "古い日記", .by = "田アキ子", .want = null },
    });
}

test "what comes before a track number is no song" {
    const red = "Taylor Swift - Red 04. I Knew You Were Trouble";
    try run(&.{
        .{ .title = red, .artist = "Taylor Swift", .ms = 219_000, .found = "Red", .by = "Taylor Swift", .length = 223_000, .want = null },
        .{ .title = red, .artist = "Taylor Swift", .found = "I Knew You Were Trouble", .by = "Taylor Swift", .want = .high },
        // The title alone does not count when it names somebody before the number.
        .{ .title = "周杰倫 04. 晴天", .artist = "", .found = "晴天", .by = "刘瑞琦", .want = null },
    });
}

test "a zero and a space alone may be a track number or the song's own" {
    const bonnie = "03 Bonnie & Clyde";
    try run(&.{
        .{ .title = bonnie, .artist = "JAY-Z / Beyoncé", .found = "'03 Bonnie & Clyde", .by = "JAY-Z / Beyoncé", .want = .high },
        .{ .title = "01 晴天", .artist = "周杰倫", .found = "晴天", .by = "周杰伦", .want = .high },
        .{ .title = "01 晴天", .artist = "", .found = "晴天", .by = "周杰伦", .want = .low },
        // A mark settles it.
        .{ .title = "03. Bonnie & Clyde", .artist = "JAY-Z", .found = "'03 Bonnie & Clyde", .by = "JAY-Z", .want = null },
    });
}
