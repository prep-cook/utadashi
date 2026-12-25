//! Lyric parsing and title matching.

pub const lrc = @import("lrc.zig");
pub const yrc = @import("yrc.zig");
pub const krc = @import("krc.zig");
pub const qrc = @import("qrc.zig");
pub const ttml = @import("ttml.zig");
pub const payload = @import("payload.zig");
pub const credits = @import("credits.zig");
pub const script = @import("script.zig");
pub const match = @import("match/match.zig");

test {
    _ = .{ lrc, yrc, krc, qrc, ttml, payload, credits, script, match };
}
