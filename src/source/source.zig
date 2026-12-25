//! Lyrics from local files and online services, and covers.

pub const local = @import("local.zig");
pub const cover = @import("cover.zig");
pub const http = @import("http.zig");
pub const netease = @import("netease.zig");
pub const kugou = @import("kugou.zig");
pub const qqmusic = @import("qqmusic.zig");
pub const lrclib = @import("lrclib.zig");
pub const amll = @import("amll.zig");
pub const singable = @import("shared.zig").singable;

test {
    _ = .{ local, cover, http, netease, kugou, qqmusic, lrclib, amll };
}
