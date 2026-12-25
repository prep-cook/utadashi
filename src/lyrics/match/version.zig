//! Words that say which recording of a song is meant. Its words may be the same, but the times of
//! its lyric lines are not, so a version on one side only is a different song to us.

const std = @import("std");
const fold = @import("fold.zig");

/// `other` is any further version a title names, such as 抒情版 or "Taylor's Version".
pub const Version = enum { live, cover, instrumental, karaoke, remix, acoustic, sped_up, slowed, tv_size, demo, edit, extended, first_take, other };

pub const Set = std.EnumSet(Version);

const Marker = struct { version: Version, words: []const []const u21 };

/// Written folded: lower case, Simplified, no spaces or punctuation.
const markers = [_]Marker{
    .{ .version = .live, .words = fold.decodeAll(&.{ "live", "现场", "演唱会", "ライブ" }) },
    .{ .version = .cover, .words = fold.decodeAll(&.{ "cover", "翻唱", "翻自", "カバー", "歌ってみた" }) },
    .{ .version = .instrumental, .words = fold.decodeAll(&.{ "instrumental", "inst", "offvocal", "伴奏", "无人声", "backingtrack", "纯音乐", "钢琴版", "インスト", "オフボーカル" }) },
    .{ .version = .karaoke, .words = fold.decodeAll(&.{ "karaoke", "卡拉ok", "カラオケ" }) },
    .{ .version = .remix, .words = fold.decodeAll(&.{ "remix", "dj版", "混音", "リミックス" }) },
    .{ .version = .acoustic, .words = fold.decodeAll(&.{ "acoustic", "acounstic", "unplugged", "原声版", "弹唱", "弾き語り", "アコースティック" }) },
    .{ .version = .sped_up, .words = fold.decodeAll(&.{ "spedup", "nightcore", "加速版" }) },
    .{ .version = .slowed, .words = fold.decodeAll(&.{ "slowed", "reverb", "reverbed", "慢速版", "降速版" }) },
    .{ .version = .tv_size, .words = fold.decodeAll(&.{ "tvsize", "tvver", "tvサイズ", "テレビサイズ", "openingtitleversion" }) },
    .{ .version = .demo, .words = fold.decodeAll(&.{"demo"}) },
    .{ .version = .edit, .words = fold.decodeAll(&.{"edit"}) },
    .{ .version = .extended, .words = fold.decodeAll(&.{"extended"}) },
    .{ .version = .first_take, .words = fold.decodeAll(&.{"thefirsttake"}) },
};

/// What a version nobody listed ends in.
const suffixes = fold.decodeAll(&.{ "版", "ver", "version", "バージョン" });

/// What an annotation says about a version without telling it from another.
const fillers = fold.decodeAll(&.{ "at", "in", "from", "by", "the", "video" });

/// Languages as titles name them, each to be read as its first word.
const languages = [_][]const []const u21{
    fold.decodeAll(&.{ "粤语", "广东话", "cantonese" }),
    fold.decodeAll(&.{ "国语", "普通话", "mandarin" }),
    fold.decodeAll(&.{ "日语", "日文", "日本语", "japanese" }),
    fold.decodeAll(&.{ "英语", "英文", "english" }),
    fold.decodeAll(&.{ "韩语", "韩文", "korean" }),
};

/// The versions one annotation or segment of a title names.
pub fn of(span: []const u21) Set {
    var found: Set = .empty;
    for (markers) |marker| {
        for (marker.words) |word| {
            if (fold.find(span, word, 0) != null) found.insert(marker.version);
        }
    }
    if (found.count() == 0 and endingAt(span, suffixes) != null) found.insert(.other);
    return found;
}

/// Overwrite the version words with spaces, to see what else a text says.
pub fn blank(buf: []u21) void {
    for (markers) |marker| {
        for (marker.words) |word| fold.blank(buf, word);
    }
    for (suffixes) |word| fold.blank(buf, word);
}

/// The words of an annotation that tell its version from others of the kind, as "Kungs" in
/// "Kungs Remix" or "Taipei" in "Live at Taipei". Empty for a plain "Live".
pub fn qualifier(arena: std.mem.Allocator, span: []const u21) ![]const u21 {
    const rest = try arena.dupe(u21, span);
    blank(rest);
    for (fillers) |word| fold.blank(rest, word);
    const name = try fold.key(arena, rest);
    for (languages) |language| {
        for (language) |word| {
            if (std.mem.eql(u21, name, word)) return language[0];
        }
    }
    return name;
}

/// The length of `span` without the version words it ends in, as in "晴天 Live版".
/// A span that is nothing but such words is a name, and keeps them.
pub fn trimmed(span: []const u21) usize {
    var end = span.len;
    while (true) {
        const start = endingAt(span[0..end], suffixes) orelse marked: {
            for (markers) |marker| {
                if (endingAt(span[0..end], marker.words)) |from| break :marked from;
            }
            return end;
        };
        for (span[0..start]) |cp| {
            if (fold.isWord(cp)) break;
        } else return end;
        end = start;
    }
}

/// Where one of `words` starts, if only punctuation follows it.
fn endingAt(span: []const u21, words: []const []const u21) ?usize {
    for (words) |word| {
        var start: usize = 0;
        while (fold.find(span, word, start)) |range| : (start = range.from + 1) {
            for (span[range.to..]) |cp| {
                if (fold.isWord(cp)) break;
            } else return range.from;
        }
    }
    return null;
}
