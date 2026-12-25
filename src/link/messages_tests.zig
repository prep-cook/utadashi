//! What may be said over the connection, and what ends it.

const std = @import("std");
const linux = std.os.linux;
const preferences = @import("preferences");
const link = @import("link.zig");
const tests = @import("tests.zig");
const ToProgram = link.ToProgram;
const ToWindow = link.ToWindow;
const Fixture = tests.Fixture;
const expectFromProgram = tests.expectFromProgram;
const expectGone = tests.expectGone;
const expectMessage = tests.expectMessage;
const finish = tests.finish;
const receive = tests.receive;

const testing = std.testing;
const gpa = testing.allocator;

test "every message to the program arrives as it was sent" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    defer client.deinit();
    for ([_]ToProgram{
        .{ .hello = .{ .window = .search, .token = "activate-1" } },
        .{ .change = .{ .change = .{ .font = try .from("Noto Sans \"CJK\"\n") }, .commit = false } },
        .{ .change = .{ .change = .{ .opacity = 0.35 }, .commit = true } },
        .{ .change = .{ .change = .{ .sources = (preferences.Settings{}).sources }, .commit = true } },
        .{ .output = "HDMI-A-1" },
        .{ .lock = true },
        .reset_position,
        .{ .autostart = false },
        .{ .blur_strength = 15 },
        .{ .closed = .search },
        .{ .search = .{ .song = 2, .number = 3, .title = "歌うたい", .artist = "" } },
        .{ .choose = .{ .song = 2, .lyrics = .{ .provider = .kugou, .id = "abc" } } },
        .{ .choose_file = .{ .song = 2, .path = "/music/歌.lrc" } },
        .{ .no_lyrics = .{ .song = 2 } },
    }) |message| {
        try client.send(message);
        try f.turn();
        try expectMessage(&f.server, message);
    }
}

test "every message to a window arrives as it was sent" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    defer client.deinit();
    const result: link.Result = .{
        .song = .{ .provider = .netease, .id = "1" },
        .title = "t",
        .artist = "a",
        .album = "",
        .duration = null,
        .timing = .word,
        .lines = &.{.{ .start = 1200, .text = "一" }},
        .in_use = true,
    };
    for ([_]ToWindow{
        .{ .state = .{ .settings = .{ .size = 52.5 }, .outputs = &.{ "DP-1", "DP-2" }, .output = "DP-2", .output_width = 4096, .locked = true, .autostart = false, .blur_strength = null, .blurs = true } },
        .{ .song = .{ .number = 1, .track = .{ .title = "t", .artist = "a", .duration = 1000 }, .cover = "/run/cover" } },
        .{ .song = .{ .number = 1, .track = .{ .title = "t" }, .cover = null } },
        .{ .song = .{ .number = 2, .track = null, .cover = null } },
        .{ .results = .{ .song = 1, .search = 3, .songs = &.{result} } },
        .{ .searched = .{ .song = 1, .search = 3, .incomplete = true } },
        .{ .chosen = .{ .song = 1 } },
        .{ .not_saved = .{ .song = 1 } },
        .{ .file_refused = .{ .song = 1, .path = "/a.lrc", .reason = .too_large } },
        .{ .show = .{ .window = .search, .token = "x" } },
        .busy,
    }) |message| {
        try f.server.send(message);
        try expectFromProgram(&f, &client, message);
    }
}

test "a line that is not a message with good values ends the connection" {
    for ([_][]const u8{
        "{",
        "",
        "{\"lock\":true,\"more\":1}",
        "{\"choose\":{\"song\":1,\"lyrics\":{\"provider\":\"kugou\",\"id\":\"a\",\"more\":1}}}",
        "{\"choose\":{\"song\":1,\"lyrics\":{\"provider\":\"kugou\"}}}",
        // `enabled` has a default, which must not stand in for it.
        "{\"change\":{\"change\":{\"sources\":[{\"provider\":\"netease\"},{\"provider\":\"kugou\"},{\"provider\":\"qqmusic\"},{\"provider\":\"lrclib\"}]},\"commit\":true}}",
        "{\"change\":{\"change\":{\"size\":200},\"commit\":true}}",
        "{\"change\":{\"change\":{\"font\":\"\"},\"commit\":true}}",
        "{\"blur_strength\":0}",
        "{\"blur_strength\":16}",
        "{\"choose_file\":{\"song\":1,\"path\":\"song.lrc\"}}",
        "{\"choose_file\":{\"song\":1,\"path\":\"/a\\u0000b\"}}",
        "{\"output\":\"\xff\"}",
        "{\"output\":[255]}",
    }) |line| {
        var f: Fixture = undefined;
        try f.start();
        defer f.stop();
        var client = try f.greeted();
        defer client.deinit();
        try f.write(&client, line);
        try f.write(&client, "\n");
        expectGone(&f.server) catch |err| {
            std.debug.print("accepted: {s}\n", .{line});
            return err;
        };
    }
}

test "a window drops a program that says something wrong" {
    const state = "{\"state\":{\"settings\":{},\"outputs\":[],\"output\":\"\",\"locked\":false,\"autostart\":false,\"blur_strength\":null,\"blurs\":true}}\n";
    const line = "{\"start\":0,\"text\":\"\"}";
    const seven = "{\"results\":{\"song\":1,\"search\":1,\"songs\":[{\"song\":{\"provider\":\"netease\",\"id\":\"\"},\"title\":\"\",\"artist\":\"\",\"album\":\"\",\"duration\":null,\"timing\":\"line\",\"lines\":[" ++
        (line ++ ",") ++ (line ++ ",") ++ (line ++ ",") ++ (line ++ ",") ++ (line ++ ",") ++ (line ++ ",") ++ line ++ "],\"in_use\":false}]}}\n";
    for ([_][]const u8{
        state,
        seven,
        "{\"song\":{\"number\":1,\"track\":{\"title\":\"\",\"artist\":\"\",\"album\":\"\",\"duration\":null,\"url\":\"\"},\"cover\":\"cover\"}}\n",
    }) |wrong| {
        var f: Fixture = undefined;
        try f.start();
        defer f.stop();
        var client = try f.greeted();
        defer client.deinit();
        const fd = f.server.window.?.fd;
        try testing.expectEqual(wrong.len, linux.sendto(fd, wrong.ptr, wrong.len, 0, null, 0));
        const event = try receive(&f, &client);
        if (event == .message) event.message.deinit();
        try testing.expect(event == .gone);
    }
}

test "what the other end would not accept is not sent" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    defer client.deinit();
    try testing.expectError(error.InvalidMessage, client.send(.{ .choose_file = .{ .song = 1, .path = "/\xff" } }));
    try testing.expectError(error.InvalidMessage, client.send(.{ .blur_strength = 16 }));
    var state: link.State = .{ .settings = .{}, .outputs = &.{}, .output = "", .output_width = null, .locked = false, .autostart = false, .blur_strength = 16, .blurs = true };
    try testing.expectError(error.InvalidMessage, f.server.send(.{ .state = state }));
    state.blur_strength = null;
    state.settings.size = 200;
    try testing.expectError(error.InvalidMessage, f.server.send(.{ .state = state }));
    try testing.expectError(error.InvalidMessage, f.server.send(.{ .song = .{ .number = 1, .track = .{ .title = "\xff" }, .cover = null } }));
    const text = try gpa.alloc(u8, link.line_max);
    defer gpa.free(text);
    @memset(text, 'x');
    try testing.expectError(error.InvalidMessage, client.send(.{ .output = text }));
    try testing.expectError(error.InvalidMessage, f.server.send(.{ .show = .{ .window = .settings, .token = text } }));
    // The longest line there is.
    const longest: ToProgram = .{ .output = text[0 .. link.line_max - "{\"output\":\"\"}".len] };
    try client.send(longest);
    try finish(&f, &client);
    try expectMessage(&f.server, longest);
}
