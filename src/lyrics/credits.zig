//! Takes the production credits off the start and the end of lyrics, so they are not
//! shown as sung. In doubt a line stays.

const std = @import("std");
const types = @import("types");
const hanzi = @import("hanzi");

/// Found anywhere in a label. Simplified, which every label is folded to first.
const roles = [_][]const u8{
    "作词",
    "作曲",
    "编曲",
    "制作",
    "制谱",
    "监制",
    "总监",
    "出品",
    "录音",
    "混音",
    "缩混",
    "母带",
    "和声",
    "伴唱",
    "配唱",
    "主唱",
    "演唱",
    "吉他",
    "贝斯",
    "架子鼓",
    "爵士鼓",
    "手鼓",
    "键盘",
    "钢琴",
    "提琴",
    "唢呐",
    "口琴",
    "弦乐",
    "交响乐",
    "铜管",
    "打击乐",
    "统筹",
    "企划",
    "推广",
    "发行",
    "厂牌",
    "经纪",
    "鸣谢",
    "封面设计",
    "文案",
    "工程师",
    "编辑",
};
/// Too short to search for: a whole part of a label only.
const short_roles = [_][]const u8{ "词", "曲", "鼓", "op", "sp" };
/// Whole words, in either case.
const words = [_][]const u8{
    "lyrics",   "lyricist",  "written",     "composed",  "composer",  "produced", "producer",
    "arranged", "arranger",  "arrangement", "mixed",     "mixing",    "mastered", "mastering",
    "recorded", "recording", "engineer",    "conductor", "vocal",     "vocals",   "guitar",
    "guitars",  "bass",      "drum",        "drums",     "violin",    "viola",    "violas",
    "cello",    "cellos",    "piano",       "keyboard",  "keyboards", "strings",
};
/// Who sings the words that follow: such a line is sung.
const parts = [_][]const u8{ "男", "女", "合" };
/// A longer label is a sentence, as is one with more characters than `max_wide` outside ASCII.
const max_label = 48;
const max_wide = 12;
/// So many unknown labels in a row are names before what they sing.
const max_unknown = 3;
/// Of a rights notice no more is read.
const max_notice = 256;

const Kind = enum {
    credit,
    /// A rights notice: goes with credits, and takes nothing by itself.
    notice,
    /// Has `label: value`, and no role is known in the label.
    labelled,
    sung_part,
    plain,
};

/// Narrows `found` to the lines between the credits, and keeps those taken off beside it.
pub fn leaveOut(found: *types.Lyrics) error{NoTimedLines}!void {
    const all = found.lines;
    const first = headLength(all);
    const end = first + tailStart(all[first..]);
    if (first == end) return error.NoTimedLines;
    found.before = all[0..first];
    found.after = all[end..];
    found.lines = all[first..end];
}

/// How many lines from the start belong to the credits.
fn headLength(lines: []const types.Line) usize {
    var length: usize = 0;
    var plain: usize = 0;
    var labelled: usize = 0;
    var credited = false;
    for (lines, 1..) |line, count| {
        switch (kind(line.text)) {
            .credit => credited = true,
            .notice => {},
            .labelled => {
                plain = 0;
                labelled += 1;
                if (labelled > max_unknown) break;
                continue;
            },
            .sung_part => break,
            .plain => {
                plain += 1;
                // A title card and an empty mark may open the file.
                const allowed: usize = if (plain == count) 2 else 1;
                if (plain > allowed) break;
                continue;
            },
        }
        plain = 0;
        labelled = 0;
        length = count;
    }
    return if (credited) length else 0;
}

/// Where the credits at the end begin: `lines.len` when there are none.
fn tailStart(lines: []const types.Line) usize {
    var start = lines.len;
    var plain: usize = 0;
    var labelled: usize = 0;
    var credited = false;
    var i = lines.len;
    while (i > 0) {
        i -= 1;
        switch (kind(lines[i].text)) {
            .credit => credited = true,
            .notice => {},
            .labelled => {
                plain = 0;
                labelled += 1;
                if (labelled > max_unknown) break;
                continue;
            },
            .sung_part => break,
            .plain => {
                // Only between two credits, never to reach the first.
                plain += 1;
                if (start == lines.len or plain > 1) break;
                continue;
            },
        }
        plain = 0;
        labelled = 0;
        start = i;
    }
    return if (credited) start else lines.len;
}

fn kind(text: []const u8) Kind {
    const found = labelKind(text);
    return if (found != .sung_part and isNotice(text)) .notice else found;
}

fn labelKind(text: []const u8) Kind {
    var at: usize = text.len;
    var colon: usize = 0;
    // Some write a bar where others write a colon.
    for ([_][]const u8{ ":", "：", "｜" }) |mark| {
        at = std.mem.find(u8, text[0..at], mark) orelse continue;
        colon = mark.len;
    }
    if (colon == 0) return .plain;
    // A line that only ends in a colon announces what is sung next.
    if (std.mem.trim(u8, text[at + colon ..], " \t").len == 0) return .plain;
    var buffer: [max_label * 4]u8 = undefined;
    const label = fold(&buffer, std.mem.trim(u8, text[0..at], " \t"), max_label) orelse return .labelled;
    for (parts) |part| {
        if (std.mem.eql(u8, label, part)) return .sung_part;
    }
    var wide: usize = 0;
    for (label) |byte| wide += @intFromBool(byte >= 0xc0);
    return if (wide <= max_wide and !isSentence(label) and hasRole(label)) .credit else .labelled;
}

/// Whether `label` has a word that sentences have and job titles have not.
fn isSentence(label: []const u8) bool {
    if (holds(label, &.{ "我", "你", "她", "说", "着", "了", "的", "是", "在", "这", "那", "不" })) return true;
    var it = std.mem.tokenizeAny(u8, label, " '");
    while (it.next()) |word| {
        for ([_][]const u8{ "the", "i", "you", "me", "my", "your" }) |common| {
            if (std.mem.eql(u8, word, common)) return true;
        }
    }
    return false;
}

fn hasRole(label: []const u8) bool {
    for (roles) |role| {
        if (std.mem.find(u8, label, role) != null) return true;
    }
    var rest = label;
    while (rest.len > 0) {
        const end = separator(rest);
        for (short_roles) |role| {
            if (std.mem.eql(u8, rest[0..end.at], role)) return true;
        }
        rest = rest[end.at + end.len ..];
    }
    for (words) |word| {
        var from: usize = 0;
        while (std.mem.findPos(u8, label, from, word)) |at| : (from = at + 1) {
            const after = at + word.len;
            if (at > 0 and std.ascii.isAlphanumeric(label[at - 1])) continue;
            if (after == label.len or !std.ascii.isAlphanumeric(label[after])) return true;
        }
    }
    return false;
}

/// The first place where a label is split, and how long the mark there is.
fn separator(label: []const u8) struct { at: usize, len: usize } {
    const marks = [_][]const u8{ "/", "&", "+", " ", "、", "／", "＆" };
    var found: usize = label.len;
    var len: usize = 0;
    for (marks) |mark| {
        const at = std.mem.find(u8, label[0..found], mark) orelse continue;
        found = at;
        len = mark.len;
    }
    return .{ .at = found, .len = len };
}

fn isNotice(text: []const u8) bool {
    if (std.mem.startsWith(u8, text, "©")) return true;
    var buffer: [max_notice * 4]u8 = undefined;
    const folded = fold(&buffer, text[0..@min(text.len, max_notice)], max_notice) orelse return false;
    if (std.mem.find(u8, folded, "未经") == null) return false;
    return holds(folded, &.{ "许可", "授权" }) and holds(folded, &.{ "翻唱", "翻录", "使用", "著作权", "版权" });
}

fn holds(text: []const u8, any: []const []const u8) bool {
    for (any) |one| {
        if (std.mem.find(u8, text, one) != null) return true;
    }
    return false;
}

/// `text` in Simplified and lower-case ASCII; null when it has more than `max` characters.
/// A character cut off at the end is left out.
fn fold(buffer: []u8, text: []const u8, max: usize) ?[]const u8 {
    var length: usize = 0;
    var count: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (count += 1) {
        const size = std.unicode.utf8ByteSequenceLength(text[i]) catch unreachable;
        if (i + size > text.len) break;
        if (count == max) return null;
        var cp = std.unicode.utf8Decode(text[i..][0..size]) catch unreachable;
        cp = if (cp < 128) std.ascii.toLower(@intCast(cp)) else hanzi.simplify(cp);
        length += std.unicode.utf8Encode(cp, buffer[length..]) catch unreachable;
        i += size;
    }
    return buffer[0..length];
}

test {
    _ = @import("credits_tests.zig");
}
