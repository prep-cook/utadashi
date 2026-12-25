//! Who performs: an artist field as a set of performers, so that order and separators do not matter.

const std = @import("std");
const fold = @import("fold.zig");

/// Words that join two names. 和 and 与 are handled apart, since names contain them.
const joins = fold.decodeAll(&.{ "featuring", "feat", "ft", "and", "with", "x", "以及" });

/// What stands between two names.
const separators = fold.decode(",、;&/|+()[]【】");

/// What the name of an uploading channel contains, so it says nothing about who sings.
const channel_words = fold.decodeAll(&.{ "channel", "频道", "record", "vevo", "music", "音乐", "official", "官方", "studio", "工作室", "entertainment", "label" });

/// What one source writes after the name of a group and another leaves out.
const group_words = fold.decodeAll(&.{ "乐队", "乐团", "组合" });

/// One performer, in each way the field writes the name.
pub const Performer = []const []const u21;

/// The field without what an upload platform appends to a performer.
pub fn performer(field: []const u8) []const u8 {
    var name = std.mem.trim(u8, field, " ");
    for ([_][]const u8{ "- Topic", "VEVO" }) |suffix| {
        if (std.ascii.endsWithIgnoreCase(name, suffix)) name = std.mem.trimEnd(u8, name[0 .. name.len - suffix.len], " ");
    }
    // A channel, and in a title the mark of a performance.
    return if (std.ascii.eqlIgnoreCase(name, "THE FIRST TAKE")) "" else name;
}

pub fn isChannel(arena: std.mem.Allocator, field: []const u8) !bool {
    const name = try fold.key(arena, (try fold.fold(arena, performer(field))).cps);
    for (channel_words) |word| {
        if (std.mem.find(u21, name, word) != null) return true;
    }
    return false;
}

/// The performers an artist field names.
pub fn performers(arena: std.mem.Allocator, field: []const u8) ![]const Performer {
    return credited(arena, (try fold.fold(arena, performer(field))).cps);
}

/// The names in an artist field, as the field writes them.
pub fn written(arena: std.mem.Allocator, field: []const u8) ![]const []const u8 {
    const vevo = std.ascii.endsWithIgnoreCase(std.mem.trim(u8, field, " "), "VEVO");
    const source = if (vevo) try spaced(arena, performer(field)) else performer(field);
    const text = try fold.fold(arena, source);
    const cps = try parted(arena, text.cps);
    var names: std.ArrayList([]const u8) = .empty;
    var from: usize = 0;
    for (0..cps.len + 1) |i| {
        if (i < cps.len and std.mem.findScalar(u21, separators, cps[i]) == null) continue;
        if (says(cps[from..i])) try names.append(arena, std.mem.trim(u8, source[text.at[from]..text.at[i]], " "));
        from = i + 1;
    }
    return names.items;
}

/// "LuisFonsi", as a VEVO channel runs a name together, with the space before each capital.
fn spaced(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (name, 0..) |byte, i| {
        if (i > 0 and std.ascii.isUpper(byte) and std.ascii.isLower(name[i - 1])) try out.append(arena, ' ');
        try out.append(arena, byte);
    }
    return out.items;
}

/// A copy of folded text with a separator over each word that joins two names.
fn parted(arena: std.mem.Allocator, text: []const u21) ![]u21 {
    const cps = try arena.dupe(u21, text);
    for (joins) |word| {
        var start: usize = 0;
        while (fold.find(cps, word, start)) |range| : (start = range.to) {
            // "X" and "With Confidence" are names: a joining word has a name on each side.
            if (says(cps[0..range.from]) and says(cps[range.to..])) @memset(cps[range.from..range.to], ',');
        }
    }
    for (cps, 0..) |*cp, i| {
        if ((cp.* == '和' or cp.* == '与') and joinsNames(cps, i)) cp.* = ',';
    }
    return cps;
}

/// The performers folded text names, each with every script of a name written in two, such as
/// "告五人 Accusefive", and a group's also without the word for one, as "王喂马乐队". Both sides of a comparison are split alike, so a name that itself holds a
/// separator, such as "Simon & Garfunkel", still agrees with itself.
pub fn credited(arena: std.mem.Allocator, text: []const u21) ![]const Performer {
    const cps = try parted(arena, text);
    var out: std.ArrayList(Performer) = .empty;
    var parts = std.mem.splitAny(u21, cps, separators);
    while (parts.next()) |part| {
        const name = try fold.key(arena, part);
        if (name.len == 0) continue;
        var cjk: std.ArrayList(u21) = .empty;
        var latin: std.ArrayList(u21) = .empty;
        for (name) |cp| try (if (fold.isCjk(cp)) &cjk else &latin).append(arena, cp);
        var spellings: std.ArrayList([]const u21) = .empty;
        try spellings.append(arena, name);
        // Not the "P" of 黒うさP, which many names end in.
        for ([_][]const u21{ cjk.items, latin.items }) |half| {
            if (half.len > 1 and half.len < name.len) try spellings.append(arena, half);
        }
        for (group_words) |word| {
            // 爱乐团 without its last word would be any 爱.
            if (std.mem.endsWith(u21, name, word) and name.len > word.len + 1) try spellings.append(arena, name[0 .. name.len - word.len]);
        }
        try out.append(arena, spellings.items);
    }
    return out.items;
}

/// Every spelling of every performer.
pub fn spelled(arena: std.mem.Allocator, list: []const Performer) ![]const []const u21 {
    return std.mem.concat(arena, []const u21, list);
}

fn says(cps: []const u21) bool {
    for (cps) |cp| {
        if (fold.isWord(cp)) return true;
    }
    return false;
}

/// 和 or 与 joins two names when it stands alone or has two letters on each side; 山田和樹 is one person.
fn joinsNames(cps: []const u21, i: usize) bool {
    if (i < 2 or i + 2 >= cps.len) return false;
    if (cps[i - 1] == ' ' and cps[i + 1] == ' ') return true;
    for ([_]usize{ i - 2, i - 1, i + 1, i + 2 }) |near| {
        if (!fold.isWord(cps[near])) return false;
    }
    return true;
}
