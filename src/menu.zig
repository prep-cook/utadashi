//! The entries of the tray's menu and of the panel's, which are the same: their order, their
//! words, and which can be chosen.

const std = @import("std");
const text = @import("text");

/// What a person can choose. `toggle`, showing or hiding, is a click on the tray's icon.
pub const Choice = enum { show, hide, toggle, lock, unlock, search, wrong, from_line, earlier, later, reset_timing, next_output, reset_position, settings, quit };

/// What the entries depend on.
pub const State = struct {
    /// Of the labels.
    language: text.Language,
    /// By the person's choice.
    hidden: bool = false,
    locked: bool = false,
    /// A song plays or is paused, for which lyrics can be chosen.
    playing: bool = false,
    /// The panel has a song's lyrics, which can be refused or shifted.
    song: bool = false,
    /// Those lyrics are shifted.
    shifted: bool = false,
    /// There is another screen to move the panel to.
    several_screens: bool = false,
};

/// In the order shown. The `_rule` ones are separators.
pub const Item = enum(i32) {
    visibility = 1,
    lock,
    song_rule,
    search,
    wrong,
    from_line,
    earlier,
    later,
    reset_timing,
    output_rule,
    next_output,
    reset_position,
    settings,
    quit_rule,
    quit,

    /// Null for a separator.
    pub fn label(self: Item, state: State) ?[:0]const u8 {
        const key: text.Key = switch (self) {
            .visibility => if (state.hidden) .menu_show else .menu_hide,
            .lock => if (state.locked) .menu_unlock else .menu_lock,
            .search => .menu_search,
            .wrong => .menu_wrong,
            .from_line => .menu_from_line,
            .earlier => .menu_earlier,
            .later => .menu_later,
            .reset_timing => .menu_reset_timing,
            .next_output => .menu_next_output,
            .reset_position => .menu_reset_position,
            .settings => .menu_settings,
            .quit => .menu_quit,
            .song_rule, .output_rule, .quit_rule => return null,
        };
        return text.get(state.language, key);
    }

    pub fn enabled(self: Item, state: State) bool {
        return switch (self) {
            .search => state.playing,
            .wrong, .from_line, .earlier, .later => state.song,
            .reset_timing => state.song and state.shifted,
            .next_output => state.several_screens,
            else => true,
        };
    }

    /// What clicking it asks for while it reads as `state` has it.
    pub fn choice(self: Item, state: State) ?Choice {
        if (!self.enabled(state)) return null;
        return switch (self) {
            .visibility => if (state.hidden) .show else .hide,
            .lock => if (state.locked) .unlock else .lock,
            .search => .search,
            .wrong => .wrong,
            .from_line => .from_line,
            .earlier => .earlier,
            .later => .later,
            .reset_timing => .reset_timing,
            .next_output => .next_output,
            .reset_position => .reset_position,
            .settings => .settings,
            .quit => .quit,
            .song_rule, .output_rule, .quit_rule => null,
        };
    }
};

const testing = std.testing;

fn expectItems(state: State, expected: []const u8) !void {
    var buffer: [512]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    for (std.enums.values(Item)) |item| {
        const label = item.label(state) orelse {
            try out.writeAll("-\n");
            continue;
        };
        try out.print("{s}{s}\n", .{ label, if (item.enabled(state)) "" else " (off)" });
    }
    try testing.expectEqualStrings(expected, out.buffered());
}

test "the menu's order and words follow the state" {
    try expectItems(.{ .language = .zh_tw, .playing = true, .song = true, .shifted = true, .several_screens = true }, "隱藏歌詞\n鎖定\n-\n選擇歌詞…\n更換歌詞\n從這句開始…\n提前 0.1 秒\n延後 0.1 秒\n重設歌詞時間\n-\n移至下一個螢幕\n重設位置\n設定…\n-\n結束\n");
    // A song without lyrics, or a hidden panel: only choosing them is left.
    try expectItems(.{ .language = .en, .playing = true }, "Hide lyrics\nLock\n-\nChoose lyrics…\nTry other lyrics (off)\nStart from this line… (off)\nEarlier by 0.1 s (off)\nLater by 0.1 s (off)\nReset lyrics timing (off)\n-\nMove to next screen (off)\nReset position\nSettings…\n-\nQuit\n");
    try expectItems(.{ .language = .zh_tw, .hidden = true, .locked = true }, "顯示歌詞\n解除鎖定\n-\n選擇歌詞… (off)\n更換歌詞 (off)\n從這句開始… (off)\n提前 0.1 秒 (off)\n延後 0.1 秒 (off)\n重設歌詞時間 (off)\n-\n移至下一個螢幕 (off)\n重設位置\n設定…\n-\n結束\n");
}

test "a click asks for what the item reads, and an item that is off for nothing" {
    const shown: State = .{ .language = .en, .playing = true, .song = true };
    const shifted: State = .{ .language = .en, .playing = true, .song = true, .shifted = true };
    const hidden: State = .{ .language = .en, .hidden = true, .locked = true, .several_screens = true };
    const cases = [_]struct { Item, State, ?Choice }{
        .{ .visibility, shown, .hide },
        .{ .visibility, hidden, .show },
        .{ .lock, shown, .lock },
        .{ .lock, hidden, .unlock },
        .{ .search, shown, .search },
        .{ .search, hidden, null },
        .{ .settings, hidden, .settings },
        .{ .wrong, shown, .wrong },
        .{ .wrong, hidden, null },
        .{ .earlier, shown, .earlier },
        .{ .earlier, hidden, null },
        .{ .later, shown, .later },
        .{ .later, hidden, null },
        .{ .reset_timing, shifted, .reset_timing },
        .{ .reset_timing, shown, null },
        .{ .next_output, hidden, .next_output },
        .{ .next_output, shown, null },
        .{ .reset_position, hidden, .reset_position },
        .{ .quit, hidden, .quit },
        .{ .song_rule, shown, null },
    };
    for (cases) |case| try testing.expectEqual(case[2], case[0].choice(case[1]));
}
