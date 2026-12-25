//! Which content a card shows, as a number: another one crosses over from it.

const std = @import("std");
const types = @import("types");
const State = @import("scene.zig").State;

/// Another number for every line or card that takes the place of one before it. A
/// countdown stepping changes what a card says and not which it is.
pub fn identify(state: State, panel: types.Panel) u64 {
    const content = panel.content;
    var hash: std.hash.Wyhash = .init(0);
    hash.update(&.{@backingInt(content)});
    if (panel.context) |context| {
        hash.update(context.previous);
        hash.update("\x00");
        hash.update(context.next);
        hash.update("\x00");
    }
    switch (content) {
        .status => |status| hash.update(status.text),
        .song => |card| {
            identifyRow(&hash, card.title);
            if (card.below) |below| identifyRow(&hash, below);
        },
        .lyric => |lyric| {
            // The same words may be sung twice in a row.
            if (state.notice == null) hash.update(std.mem.asBytes(&state.view.lyric.line));
            hash.update(lyric.text);
            hash.update("\x00");
            hash.update(lyric.translation orelse "\x00");
        },
    }
    return hash.final();
}

fn identifyRow(hash: *std.hash.Wyhash, row: types.Panel.Status) void {
    hash.update(row.text);
    hash.update("\x00");
    if (row.widest == null) hash.update(row.tail);
    hash.update("\x00");
}
