//! Panel, tray and command strings in three languages.

const std = @import("std");

pub const Language = enum {
    en,
    zh_tw,
    zh_cn,

    /// As BCP 47 has it.
    pub fn tag(self: Language) [:0]const u8 {
        return switch (self) {
            .en => "en",
            .zh_tw => "zh-tw",
            .zh_cn => "zh-cn",
        };
    }
};

pub const Key = enum {
    waiting,
    searching,
    no_lyrics,
    offline,
    earlier,
    later,
    seconds,
    on_time,
    size,
    menu_show,
    menu_hide,
    menu_lock,
    menu_unlock,
    menu_search,
    menu_wrong,
    menu_from_line,
    menu_earlier,
    menu_later,
    menu_reset_timing,
    menu_next_output,
    menu_reset_position,
    menu_settings,
    menu_quit,
    from_line_heading,
    shown_now,
    tip_larger,
    tip_smaller,
    tip_more,
    not_running,
    no_answer,
    no_bus,
    bus_lost,
    no_display,
    display_lost,
    no_layer_shell,
    unusable_compositor,
    settings_broken,
    no_settings_program,
    settings_not_saved,
    help,
};

/// No field has a default and `strings` handles every key, so a missing translation does not compile.
const Strings = struct { en: [:0]const u8, zh_tw: [:0]const u8, zh_cn: [:0]const u8 };

pub fn get(language: Language, key: Key) [:0]const u8 {
    const all = strings(key);
    return switch (language) {
        inline else => |tag| @field(all, @tagName(tag)),
    };
}

/// The variables that say in which language a person reads.
pub const Locale = struct {
    /// `LANGUAGE`, a list such as "zh_TW:en". KDE writes the language chosen in its settings
    /// here and leaves the others to the formats.
    preferred: ?[]const u8 = null,
    lc_all: ?[]const u8 = null,
    lc_messages: ?[]const u8 = null,
    lang: ?[]const u8 = null,

    pub fn from(environment: *const std.process.Environ.Map) Locale {
        return .{
            .preferred = environment.get("LANGUAGE"),
            .lc_all = environment.get("LC_ALL"),
            .lc_messages = environment.get("LC_MESSAGES"),
            .lang = environment.get("LANG"),
        };
    }

    /// The locale of messages, ranked as gettext does it. Null when none is set.
    pub fn name(self: Locale) ?[]const u8 {
        const base = for ([_]?[]const u8{ self.lc_all, self.lc_messages, self.lang }) |variable| {
            if (variable) |value| {
                if (value.len > 0) break value;
            }
        } else return null;
        // Programs that must print the same everywhere are run in the C locale.
        const plain = base[0 .. std.mem.findAny(u8, base, ".@") orelse base.len];
        if (std.mem.eql(u8, plain, "C") or std.mem.eql(u8, plain, "POSIX")) return base;
        var list = std.mem.tokenizeScalar(u8, self.preferred orelse "", ':');
        // The first language there are words for.
        while (list.next()) |entry| {
            var parts = std.mem.tokenizeAny(u8, entry, "_-.@");
            const code = parts.next() orelse continue;
            if (std.ascii.eqlIgnoreCase(code, "zh") or std.ascii.eqlIgnoreCase(code, "en")) return entry;
        }
        return base;
    }
};

/// The language of messages.
pub fn languageOf(from: Locale) Language {
    const locale = from.name() orelse return .en;
    // "zh_TW.UTF-8@modifier"
    const name = locale[0 .. std.mem.findAny(u8, locale, ".@") orelse locale.len];
    var parts = std.mem.splitAny(u8, name, "_-");
    const code = parts.first();
    // Locale names are written in either case, such as "zh_tw".
    if (!std.ascii.eqlIgnoreCase(code, "zh")) return .en;
    // A written script says more than a region: "zh_Hans_HK" is Simplified.
    while (parts.next()) |part| {
        if (std.ascii.eqlIgnoreCase(part, "Hans")) return .zh_cn;
        for ([_][]const u8{ "Hant", "TW", "HK", "MO" }) |traditional| {
            if (std.ascii.eqlIgnoreCase(part, traditional)) return .zh_tw;
        }
    }
    return .zh_cn;
}

/// Writes into `buffer` how far the lyrics are shifted: `ms` earlier, later when negative.
pub fn adjustmentLine(
    gpa: std.mem.Allocator,
    buffer: *std.ArrayList(u8),
    language: Language,
    ms: i64,
) ![]const u8 {
    buffer.clearRetainingCapacity();
    if (ms == 0) {
        try buffer.appendSlice(gpa, get(language, .on_time));
        return buffer.items;
    }
    const size = @abs(ms);
    try buffer.print(gpa, "{s} {d}.{d} {s}", .{
        get(language, if (ms > 0) .earlier else .later),
        size / 1000,
        size % 1000 / 100,
        get(language, .seconds),
    });
    return buffer.items;
}

/// Writes into `buffer` the lyric size in logical pixels.
pub fn sizeLine(gpa: std.mem.Allocator, buffer: *std.ArrayList(u8), language: Language, size: u32) ![]const u8 {
    buffer.clearRetainingCapacity();
    try buffer.print(gpa, "{s} {d}", .{ get(language, .size), size });
    return buffer.items;
}

/// What is said beside a song's name: the state of its lookup, or the seconds to its next line.
pub const Note = union(enum) { state: Key, seconds: u32 };

/// Writes `note` into `buffer`, set `apart` from something before it on the row.
pub fn noteLine(gpa: std.mem.Allocator, buffer: *std.ArrayList(u8), language: Language, apart: bool, note: Note) ![]const u8 {
    buffer.clearRetainingCapacity();
    if (apart) try buffer.appendSlice(gpa, " · ");
    switch (note) {
        .state => |key| try buffer.appendSlice(gpa, get(language, key)),
        .seconds => |seconds| try buffer.print(gpa, "{d} {s}", .{ seconds, get(language, .seconds) }),
    }
    return buffer.items;
}

fn strings(key: Key) Strings {
    return switch (key) {
        .waiting => .{ .en = "Waiting for playback", .zh_tw = "等待播放", .zh_cn = "等待播放" },
        .searching => .{ .en = "searching", .zh_tw = "搜尋中", .zh_cn = "搜索中" },
        .no_lyrics => .{ .en = "no lyrics", .zh_tw = "沒有歌詞", .zh_cn = "没有歌词" },
        .offline => .{ .en = "cannot connect", .zh_tw = "無法連線", .zh_cn = "无法连接" },
        .earlier => .{ .en = "Lyrics earlier by", .zh_tw = "歌詞提前", .zh_cn = "歌词提前" },
        .later => .{ .en = "Lyrics later by", .zh_tw = "歌詞延後", .zh_cn = "歌词延后" },
        .seconds => .{ .en = "s", .zh_tw = "秒", .zh_cn = "秒" },
        .on_time => .{ .en = "Lyrics timing reset", .zh_tw = "歌詞時間已重設", .zh_cn = "歌词时间已重置" },
        .size => .{ .en = "Size", .zh_tw = "大小", .zh_cn = "大小" },
        .menu_show => .{ .en = "Show lyrics", .zh_tw = "顯示歌詞", .zh_cn = "显示歌词" },
        .menu_hide => .{ .en = "Hide lyrics", .zh_tw = "隱藏歌詞", .zh_cn = "隐藏歌词" },
        .menu_lock => .{ .en = "Lock", .zh_tw = "鎖定", .zh_cn = "锁定" },
        .menu_unlock => .{ .en = "Unlock", .zh_tw = "解除鎖定", .zh_cn = "解除锁定" },
        .menu_search => .{ .en = "Choose lyrics…", .zh_tw = "選擇歌詞…", .zh_cn = "选择歌词…" },
        .menu_wrong => .{ .en = "Try other lyrics", .zh_tw = "更換歌詞", .zh_cn = "更换歌词" },
        .menu_from_line => .{ .en = "Start from this line…", .zh_tw = "從這句開始…", .zh_cn = "从这句开始…" },
        .menu_earlier => .{ .en = "Earlier by 0.1 s", .zh_tw = "提前 0.1 秒", .zh_cn = "提前 0.1 秒" },
        .menu_later => .{ .en = "Later by 0.1 s", .zh_tw = "延後 0.1 秒", .zh_cn = "延后 0.1 秒" },
        .menu_reset_timing => .{ .en = "Reset lyrics timing", .zh_tw = "重設歌詞時間", .zh_cn = "重置歌词时间" },
        .menu_next_output => .{ .en = "Move to next screen", .zh_tw = "移至下一個螢幕", .zh_cn = "移至下一个屏幕" },
        .menu_reset_position => .{ .en = "Reset position", .zh_tw = "重設位置", .zh_cn = "重置位置" },
        .menu_settings => .{ .en = "Settings…", .zh_tw = "設定…", .zh_cn = "设置…" },
        .menu_quit => .{ .en = "Quit", .zh_tw = "結束", .zh_cn = "退出" },
        // The names of the bar's buttons that also say the faster way.
        .from_line_heading => .{ .en = "Click the line being sung", .zh_tw = "唱到哪一句，就點哪一句", .zh_cn = "唱到哪一句，就点哪一句" },
        .shown_now => .{ .en = "Shown now", .zh_tw = "現在顯示", .zh_cn = "当前显示" },
        .tip_larger => .{ .en = "Larger (wheel up)", .zh_tw = "放大（滾輪向上）", .zh_cn = "放大（滚轮向上）" },
        .tip_smaller => .{ .en = "Smaller (wheel down)", .zh_tw = "縮小（滾輪向下）", .zh_cn = "缩小（滚轮向下）" },
        .tip_more => .{ .en = "More (right-click)", .zh_tw = "更多（按右鍵）", .zh_cn = "更多（按右键）" },
        .not_running => .{
            .en = "utadashi is not running.",
            .zh_tw = "utadashi 未執行。",
            .zh_cn = "utadashi 未运行。",
        },
        .no_answer => .{
            .en = "utadashi is not responding.",
            .zh_tw = "執行中的 utadashi 沒有回應。",
            .zh_cn = "正在运行的 utadashi 没有响应。",
        },
        .no_bus => .{
            .en = "Cannot connect to the D-Bus session bus.",
            .zh_tw = "無法連線到 D-Bus 工作階段匯流排。",
            .zh_cn = "无法连接到 D-Bus 会话总线。",
        },
        .bus_lost => .{
            .en = "Lost the D-Bus session bus, so utadashi has stopped.",
            .zh_tw = "D-Bus 工作階段匯流排連線中斷，utadashi 已結束。",
            .zh_cn = "D-Bus 会话总线连接中断，utadashi 已退出。",
        },
        .no_display => .{
            .en = "Cannot connect to a Wayland display.",
            .zh_tw = "無法連線到 Wayland 顯示伺服器。",
            .zh_cn = "无法连接到 Wayland 显示服务器。",
        },
        .display_lost => .{
            .en = "Lost the Wayland display, so utadashi has stopped.",
            .zh_tw = "Wayland 顯示伺服器連線中斷，utadashi 已結束。",
            .zh_cn = "Wayland 显示服务器连接中断，utadashi 已退出。",
        },
        .no_layer_shell => .{
            .en = "The compositor does not support layer-shell, which the lyric panel needs.",
            .zh_tw = "合成器不支援 layer-shell，無法顯示歌詞面板。",
            .zh_cn = "合成器不支持 layer-shell，无法显示歌词面板。",
        },
        .unusable_compositor => unusable_compositor,
        .settings_broken => settings_broken,
        .no_settings_program => no_settings_program,
        .settings_not_saved => settings_not_saved,
        .help => help,
    };
}

const unusable_compositor: Strings = .{
    .en = "The compositor lacks an interface needed to draw the lyric panel.",
    .zh_tw = "合成器缺少繪製歌詞面板所需的介面。",
    .zh_cn = "合成器缺少绘制歌词面板所需的接口。",
};

const settings_broken: Strings = .{
    .en = "The settings file is damaged or cannot be opened. Using the defaults.",
    .zh_tw = "設定檔損壞或無法開啟，已改用預設值。",
    .zh_cn = "配置文件损坏或无法打开，已改用默认值。",
};

const no_settings_program: Strings = .{
    .en = "Cannot start the settings program utadashi-settings.",
    .zh_tw = "無法啟動設定程式 utadashi-settings。",
    .zh_cn = "无法启动设置程序 utadashi-settings。",
};

const settings_not_saved: Strings = .{
    .en = "Cannot save the settings. They last until utadashi quits.",
    .zh_tw = "無法儲存設定，僅在本次執行期間有效。",
    .zh_cn = "无法保存设置，仅在本次运行期间有效。",
};

const help: Strings = .{
    .en =
    \\Usage: utadashi [command]
    \\
    \\Without a command, show the lyric panel.
    \\
    \\  lock            lock the panel, so clicks go to the window below
    \\  unlock          unlock the panel
    \\  show            show the panel
    \\  hide            hide the panel
    \\  next-output     move the panel to the next monitor
    \\  reset-position  put the panel back at its first place
    \\  probe           print what the players announce
    \\  --version       print the version
    \\  --help          print this help
    ,
    .zh_tw =
    \\用法：utadashi [指令]
    \\
    \\不帶指令時顯示歌詞面板。
    \\
    \\  lock            鎖定面板，點擊會穿過面板
    \\  unlock          解除鎖定
    \\  show            顯示面板
    \\  hide            隱藏面板
    \\  next-output     將面板移至下一個螢幕
    \\  reset-position  將面板放回預設位置
    \\  probe           列出播放器回報的內容
    \\  --version       顯示版本
    \\  --help          顯示說明
    ,
    .zh_cn =
    \\用法：utadashi [命令]
    \\
    \\不带命令时显示歌词面板。
    \\
    \\  lock            锁定面板，点击会穿过面板
    \\  unlock          解除锁定
    \\  show            显示面板
    \\  hide            隐藏面板
    \\  next-output     将面板移至下一个屏幕
    \\  reset-position  将面板放回默认位置
    \\  probe           列出播放器报告的内容
    \\  --version       显示版本
    \\  --help          显示说明
    ,
};

const testing = std.testing;

test "the first variable that is set decides the language" {
    const cases = [_]struct { ?[]const u8, ?[]const u8, ?[]const u8, Language }{
        .{ null, null, null, .en },
        .{ null, null, "zh_TW.UTF-8", .zh_tw },
        .{ null, "zh_CN.UTF-8", "zh_TW.UTF-8", .zh_cn },
        .{ null, "ja_JP.UTF-8", "zh_TW.UTF-8", .en },
        .{ "zh_CN.UTF-8", "ja_JP.UTF-8", "zh_TW.UTF-8", .zh_cn },
        // An empty variable counts as unset.
        .{ "", "", "zh_TW", .zh_tw },
        .{ "C", "ja_JP", null, .en },
        .{ null, null, "zh_HK.UTF-8", .zh_tw },
        .{ null, null, "zh_MO", .zh_tw },
        .{ null, null, "zh-Hant", .zh_tw },
        .{ null, null, "zh_Hans_HK", .zh_cn },
        .{ null, null, "zh_SG.UTF-8", .zh_cn },
        .{ null, null, "zh", .zh_cn },
        .{ null, null, "zu_ZA", .en },
        .{ null, null, "de_DE@euro", .en },
        .{ null, null, "zh_tw.utf8", .zh_tw },
        .{ null, null, "ZH_hk", .zh_tw },
        .{ null, null, "zh_hant", .zh_tw },
        .{ null, null, "zh_hans_tw", .zh_cn },
    };
    for (cases) |case| try testing.expectEqual(case[3], languageOf(.{ .lc_all = case[0], .lc_messages = case[1], .lang = case[2] }));
}

test "KDE's language, in LANGUAGE, goes before the locale, but not before the C locale" {
    const cases = [_]struct { Locale, ?[]const u8 }{
        .{ .{ .preferred = "zh_TW", .lang = "en_AU.UTF-8" }, "zh_TW" },
        .{ .{ .preferred = "zh_TW:zh:en", .lc_all = "en_US.utf8" }, "zh_TW" },
        .{ .{ .preferred = "fr:zh_TW:en", .lang = "en_AU.UTF-8" }, "zh_TW" },
        .{ .{ .preferred = "en:zh_TW", .lang = "zh_TW.UTF-8" }, "en" },
        .{ .{ .preferred = "fr", .lang = "zh_CN.UTF-8" }, "zh_CN.UTF-8" },
        .{ .{ .preferred = "", .lang = "zh_CN.UTF-8" }, "zh_CN.UTF-8" },
        .{ .{ .preferred = ":", .lang = "zh_CN.UTF-8" }, "zh_CN.UTF-8" },
        .{ .{ .preferred = "zh_TW", .lang = "C.UTF-8" }, "C.UTF-8" },
        .{ .{ .preferred = "zh_TW" }, null },
    };
    for (cases) |case| {
        const name = case[0].name();
        if (case[1]) |expected| try testing.expectEqualStrings(expected, name.?) else try testing.expectEqual(null, name);
    }
}

test "an adjustment says which way and how far" {
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(testing.allocator);
    const gpa = testing.allocator;
    try testing.expectEqualStrings("歌詞提前 0.1 秒", try adjustmentLine(gpa, &buffer, .zh_tw, 100));
    try testing.expectEqualStrings("歌词延后 1.2 秒", try adjustmentLine(gpa, &buffer, .zh_cn, -1200));
    try testing.expectEqualStrings("Lyrics timing reset", try adjustmentLine(gpa, &buffer, .en, 0));
}

test "a size is told in each language" {
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(testing.allocator);
    const cases = [_]struct { Language, []const u8 }{ .{ .en, "Size 34" }, .{ .zh_tw, "大小 34" }, .{ .zh_cn, "大小 34" } };
    for (cases) |case| try testing.expectEqualStrings(case[1], try sizeLine(testing.allocator, &buffer, case[0], 34));
}

test "a note is a state or the seconds left, set apart where something stands before it" {
    var buffer: std.ArrayList(u8) = .empty;
    defer buffer.deinit(testing.allocator);
    const gpa = testing.allocator;
    try testing.expectEqualStrings(" · 沒有歌詞", try noteLine(gpa, &buffer, .zh_tw, true, .{ .state = .no_lyrics }));
    try testing.expectEqualStrings("12 秒", try noteLine(gpa, &buffer, .zh_cn, false, .{ .seconds = 12 }));
    try testing.expectEqualStrings(" · 3 s", try noteLine(gpa, &buffer, .en, true, .{ .seconds = 3 }));
}
