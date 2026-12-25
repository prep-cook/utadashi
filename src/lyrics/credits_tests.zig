//! What is left of a file once its credits are taken off. Names and words are made up.

const std = @import("std");
const types = @import("types");
const payload = @import("payload.zig");

const testing = std.testing;

const Case = struct {
    lines: []const []const u8,
    /// Indices of `lines` that stay: from the first to before the second.
    keep: struct { usize, usize },
};

const cases = [_]Case{
    // Simplified, with a title card; an unknown label inside the block goes too.
    .{ .lines = &.{ "纸灯 - 阿岚", "词：阿岚", "曲 : 小舟", "编曲:小舟", "打板：木木", "第一小提琴：阿青", "窗外的灯亮了", "我还醒着" }, .keep = .{ 6, 8 } },
    // Traditional labels and two colonless lines at the start.
    .{ .lines = &.{ "﻿", "紙燈 - 阿嵐", "詞：阿嵐", "監製：小舟", "錄音室：某某", "窗外的燈亮了" }, .keep = .{ 5, 6 } },
    // Without a known credit nothing goes.
    .{ .lines = &.{ "纸灯 - 阿岚", "打板：木木", "窗外的灯亮了" }, .keep = .{ 0, 3 } },
    // Two colonless lines in the middle of the head end it.
    .{ .lines = &.{ "词：阿岚", "窗外的灯亮了", "我还醒着", "曲：小舟", "天快亮了" }, .keep = .{ 1, 5 } },
    // One is passed.
    .{ .lines = &.{ "词：阿岚", "特别版", "曲：小舟", "窗外的灯亮了" }, .keep = .{ 3, 4 } },
    // Three at the start are too many.
    .{ .lines = &.{ "一", "二", "三", "词：阿岚", "四" }, .keep = .{ 0, 5 } },
    // Short roles only as a part of their own.
    .{ .lines = &.{ "OP/SP：某某唱片", "制作公司&Op：某某", "鼓：阿力", "开场" }, .keep = .{ 3, 4 } },
    .{ .lines = &.{ "他的歌词：写给远方", "stop：here", "鼓起勇气：出发", "开场" }, .keep = .{ 0, 4 } },
    // English, whole words in either case.
    .{ .lines = &.{ "Paper Lamp - Ana Vale", "LYRICS BY：Ana Vale", "Drums制作: Bo", "String Arranger & Conductor : Bo", "1st Violin：Cy", "The lamp is on" }, .keep = .{ 5, 6 } },
    .{ .lines = &.{ "Bassline: all night", "Vocalise: hold on", "The lamp is on" }, .keep = .{ 0, 3 } },
    // Who sings is not a credit, right after the credits or not.
    .{ .lines = &.{ "词：阿岚", "男：窗外的灯", "女：我还醒着", "合：天亮了", "(男)别走", "阿岚：好的" }, .keep = .{ 1, 6 } },
    .{ .lines = &.{ "词：阿岚", "男：窗外的灯", "演唱：阿岚", "天亮了" }, .keep = .{ 1, 4 } },
    .{ .lines = &.{ "词：阿岚", "合唱：窗外的灯", "我还醒着" }, .keep = .{ 1, 3 } },
    .{ .lines = &.{ "词：阿岚", "合唱：小舟", "曲：小舟", "我还醒着" }, .keep = .{ 3, 4 } },
    // Everyone sings behind a name, between two credits.
    .{ .lines = &.{ "词：阿岚", "Ana: stay", "Bo: I can't", "Ana: please", "Bo: no", "混音：小舟" }, .keep = .{ 1, 5 } },
    // Sentences that name an instrument.
    .{ .lines = &.{ "我对着钢琴说：别走", "天亮了", "Play the guitar: once more" }, .keep = .{ 0, 3 } },
    .{ .lines = &.{ "词：阿岚", "女：未经你许可，我翻唱了你的歌", "天亮了" }, .keep = .{ 1, 3 } },
    // A bar in the place of the colon.
    .{ .lines = &.{ "作词｜阿岚", "OP｜某某", "窗外｜的灯", "我还醒着" }, .keep = .{ 2, 4 } },
    // A sentence that holds a role word, and one that ends in a colon.
    .{ .lines = &.{ "你在那盘旧录音带里面轻轻对我说过的话：别走", "天亮了" }, .keep = .{ 0, 2 } },
    .{ .lines = &.{ "唱给录音机听：", "天亮了" }, .keep = .{ 0, 2 } },
    // The tail, an unknown label and one wrapped line between two credits included.
    .{ .lines = &.{ "天亮了", "风停了", "灯灭了", "吉他：阿力", "和木吉他", "贝斯：阿青", "编号：XY-01" }, .keep = .{ 0, 3 } },
    // No colonless line is passed to reach the first credit.
    .{ .lines = &.{ "天亮了", "风停了", "灯灭了", "吉他：阿力", "录于春天" }, .keep = .{ 0, 5 } },
    .{ .lines = &.{ "天亮了", "风停了", "灯灭了", "吉他：阿力", "一", "二", "贝斯：阿青" }, .keep = .{ 0, 6 } },
    .{ .lines = &.{ "天亮了", "风停了", "灯灭了", "喜欢的话，灯会回答：" }, .keep = .{ 0, 4 } },
    .{ .lines = &.{ "天亮了", "风停了", "灯灭了", "编曲：阿力", "喜欢的话，灯会回答：" }, .keep = .{ 0, 5 } },
    .{ .lines = &.{ "天亮了", "风停了", "灯灭了", "男：别走", "母带：阿青" }, .keep = .{ 0, 4 } },
    // A rights notice goes with the credits, and alone it stays.
    .{ .lines = &.{ "词：阿岚", "【未经著作权人许可不得翻唱或使用】", "天亮了", "风停了", "混音：阿力", "「未經許可 不得翻錄或使用」", "© 版权所有" }, .keep = .{ 2, 4 } },
    .{ .lines = &.{ "【未经著作权人许可不得翻唱或使用】", "天亮了", "未经你许可就想你" }, .keep = .{ 0, 3 } },
};

fn write(out: *std.Io.Writer, format: types.Payload.Format, lines: []const []const u8) !void {
    for (lines, 0..) |line, i| switch (format) {
        .lrc => try out.print("[00:{d:0>2}.00]{s}\n", .{ i + 1, line }),
        .krc => try out.print("[{d},900]<0,900,0>{s}\n", .{ (i + 1) * 1000, line }),
        else => unreachable,
    };
}

test "the credits at the start and the end are left out, and nothing else" {
    for ([_]types.Payload.Format{ .lrc, .krc }) |format| {
        for (cases) |case| {
            var text: std.Io.Writer.Allocating = .init(testing.allocator);
            defer text.deinit();
            try write(&text.writer, format, case.lines);
            errdefer std.debug.print("{t}: {s}\n", .{ format, text.written() });
            var found = try payload.parse(testing.allocator, .{ .format = format, .text = text.written() });
            defer found.deinit(testing.allocator);
            const from, const to = case.keep;
            try testing.expectEqual(to - from, found.lines.len);
            for (case.lines[from..to], found.lines, from..) |want, line, i| {
                // The empty mark is trimmed or kept by the format's own parser.
                try testing.expectEqualStrings(want, line.text);
                try testing.expectEqual(@as(types.Ms, @intCast(i + 1)) * 1000, line.start);
            }
        }
    }
}

test "lyrics of nothing but credits have no timed lines" {
    const text = "[00:01.00]词：阿岚\n[00:02.00]曲：小舟\n";
    try testing.expectError(error.NoTimedLines, payload.parse(testing.allocator, .{ .format = .lrc, .text = text }));
}
