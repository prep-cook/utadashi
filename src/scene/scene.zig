//! What the panel shows and how it takes the pointer: the content for the session's
//! view, hover and the buttons, the two animations, the input region, and whether there
//! is anything new to draw. It commits nothing itself.

const std = @import("std");
const types = @import("types");
const text = @import("text");
const session = @import("session");
const paint = @import("paint");
const overlay = @import("overlay");
const identify = @import("identity.zig").identify;
const labels = @import("label.zig");
const places = @import("places.zig");
pub const Menu = @import("menu.zig").Menu;
pub const Lines = @import("lines.zig").Lines;

const Ms = types.Ms;
/// How long the lock of a freshly locked panel shows by itself before it fades.
const lock_shown_ms = 3000;

/// What is known when a frame is composed.
pub const State = struct {
    view: session.View,
    /// What is told instead of the line for a moment.
    notice: ?session.Said = null,
    locked: bool = false,
    playing: bool = false,
    blurred: bool = true,
    /// Where the surface is now, which the pointer's position is relative to. Null
    /// before it has been anywhere.
    surface: ?overlay.Rect = null,
    style: types.Style = .{},
    /// The previous and the next line are shown where the output has room for them.
    context: bool = false,
    /// Translations are shown; the view says which.
    translation: bool = true,
    /// The size is only tried out: the panel stands as if it were chosen, and its place is kept.
    trying: bool = false,
    /// The menu is open: the bar stays as it is, wherever the pointer goes.
    menu: bool = false,
    /// The panel is following the mouse.
    dragging: bool = false,
    /// The desktop is dark, which a label follows as the menu does.
    dark: bool = true,
    where: overlay.Place,
};

/// One picture to present.
pub const Frame = struct {
    panel: types.Panel,
    spots: paint.Spots,
    layout: overlay.Layout,
    shapes: [2]overlay.Rounded,
    shape_count: usize,
    /// Something moves, so the next picture is another one.
    animate: bool,
    /// The name of the button that is lit.
    label: ?labels.Label,
    /// Whether translations were shown.
    translation: bool,
    key: Key,
    /// Whose size and place count from this picture on, and by which it was composed. Null
    /// for a size that is tried out.
    settled: ?Settled,
    /// When it was composed.
    now: f64,

    /// What the compositor should blur behind.
    pub fn blur(self: *const Frame) overlay.Shape {
        return self.shapes[0..self.shape_count];
    }
};

/// The last picture of a size that was not only tried out: what it was composed for, and
/// where on the output its card was seen.
const Settled = struct {
    size: f32,
    context: bool,
    translation: bool,
    where: overlay.Place,
    center: overlay.Point,
};

/// What a picture that does not move depends on.
const Key = struct {
    content: u64,
    /// What of the content changes without making it another. Null while a notice covers it.
    countdown: ?u32,
    sung: types.Sung,
    /// How much of the bar shows.
    bar: f32,
    locked: bool,
    pointed: ?types.Pointed,
    blurred: bool,
    /// Where the parts are on the surface; its own place on the output is not in the picture.
    spots: paint.Spots,
    input: overlay.Input,
    style: types.Style,
    label: ?labels.Label,
};

/// What a press or a release asks for.
pub const Action = union(enum) { drag, menu, button: types.Button };

pub const Scene = struct {
    gpa: std.mem.Allocator,
    language: text.Language,
    painter: paint.Painter,
    /// The text of the status line.
    status: std.ArrayList(u8) = .empty,
    /// The text of the row under it.
    countdown: std.ArrayList(u8) = .empty,
    /// On the surface as it is; null when the pointer is not on the panel.
    pointer: ?overlay.Point = null,
    /// The button the left button went down on.
    held: ?types.Button = null,
    /// The bar is on its way open while `rising`, else closed or closing. Null before the first hover.
    fade: ?struct { rising: bool, start: f64 } = null,
    /// What the menu holds the bar at, which the fade goes on from.
    held_bar: ?f32 = null,
    /// Of the content composed last, and when it replaced another.
    content: ?u64 = null,
    change_start: ?f64 = null,
    /// The card on the output when that interrupted another change, and the anchor then.
    interrupted: ?struct { card: paint.Rect, anchor: overlay.Point } = null,
    /// The frame on screen, which buttons are pressed on.
    last: ?Frame = null,
    settled: ?Settled = null,
    /// The size the buttons of the bar have asked for, which leaves the bar where it is.
    by_bar: ?f32 = null,
    /// Where the bar was then, and on which side: it stays until it is gone or the panel is moved.
    kept: ?places.Kept = null,
    labels: labels.Namer = .{},
    /// The next picture goes out even when it looks the same as the one before by
    /// what is compared: the compositor lost or found its blur, or what the key
    /// does not tell apart has changed, such as the font or the language.
    stale: bool = false,
    /// The card's width and the size it had when the wheel began to change the size.
    held_card: ?struct { width: u32, size: f32 } = null,
    /// As last noted, on the screen or off it.
    locked: bool = false,
    /// A panel that has been locked shows its lock by itself, so that the way back can be
    /// found: from the picture that brings it up until a time, by the clock of `compose`,
    /// and then fading. Being hidden meanwhile changes nothing about it.
    told_lock: union(enum) { no, unseen, until: f64 } = .no,

    pub fn init(gpa: std.mem.Allocator, language: text.Language) Scene {
        return .{ .gpa = gpa, .language = language, .painter = .init() };
    }

    pub fn deinit(self: *Scene) void {
        self.status.deinit(self.gpa);
        self.countdown.deinit(self.gpa);
        self.painter.deinit();
    }

    /// The panel left the screen: the next frame starts over, with nothing to cross over from.
    pub fn reset(self: *Scene) void {
        self.pointer = null;
        self.held = null;
        self.fade = null;
        self.content = null;
        self.change_start = null;
        self.last = null;
        self.settled = null;
        self.held_card = null;
        self.by_bar = null;
    }

    /// A button of the bar has changed the size to `size`.
    pub fn resizedByBar(self: *Scene, size: f32) void {
        const last = self.last orelse return;
        self.by_bar = size;
        self.kept = places.barKept(last.spots, last.layout.surface);
    }

    /// Where the menu opens from when the bar's button for it is pressed.
    pub fn besideBar(self: *const Scene) ?overlay.PopupFrom {
        const last = self.last orelse return null;
        return places.besideBar(last.spots, places.openButtons(last.panel, last.spots).get(.more) orelse return null);
    }

    /// Where the list of the song's lines opens from.
    pub fn underCard(self: *const Scene) ?overlay.PopupFrom {
        const last = self.last orelse return null;
        return places.underCard(last.layout.card, Lines.width);
    }

    pub fn redraw(self: *Scene) void {
        self.stale = true;
    }

    /// The strings from now on.
    pub fn setLanguage(self: *Scene, language: text.Language) void {
        self.language = language;
        self.redraw();
    }

    /// The song changed: a press on one of its buttons must not act on the next one.
    pub fn dropSongPress(self: *Scene) void {
        switch (self.held orelse return) {
            .search, .earlier, .later => self.held = null,
            .lock, .smaller, .larger, .settings, .more, .quit => {},
        }
    }

    pub fn pointerAt(self: *Scene, at: overlay.Point) void {
        self.pointer = at;
    }

    pub fn pointerLeft(self: *Scene) void {
        self.pointer = null;
        self.held = null;
    }

    /// A button acts when the left button is released over the one it went down on;
    /// a press anywhere else drags, unless the panel is locked. The right one opens the menu.
    pub fn button(self: *Scene, at: overlay.Point, code: u32, pressed: bool) ?Action {
        if (code == overlay.right_button and pressed) {
            const last = self.last orelse return null;
            if (last.panel.locked) return null;
            // The release of a button held meanwhile is none of the panel's any more.
            self.held = null;
            return .menu;
        }
        if (code != overlay.left_button) return null;
        self.pointer = at;
        const on = self.buttonAt(at);
        if (pressed) {
            self.held = on;
            const last = self.last orelse return null;
            if (on != null or last.panel.locked) return null;
            // It goes on from the middle of the card, which is not where the change has the place.
            self.endInterrupted();
            self.by_bar = null;
            self.kept = null;
            return .drag;
        }
        const held = self.held orelse return null;
        self.held = null;
        return if (on == held) .{ .button = held } else null;
    }

    pub fn cursor(self: *const Scene) overlay.Cursor {
        const at = self.pointer orelse return .default;
        return if (self.buttonAt(at) != null) .button else .default;
    }

    /// The button of the picture on screen at `at`.
    fn buttonAt(self: *const Scene, at: overlay.Point) ?types.Button {
        const last = self.last orelse return null;
        return places.buttonOn(last.panel, last.spots, at);
    }

    /// The picture for `state` at `now`, in milliseconds with their fraction, or null when
    /// the one on screen still shows it. Compose only when there is room for a picture:
    /// while something moves, each is another one.
    pub fn compose(self: *Scene, state: State, now: f64) !?Frame {
        var panel: types.Panel = .{ .content = try self.contentFor(state), .style = state.style, .locked = state.locked, .blurred = state.blurred };
        // Which rows are shown is decided here, for all that follows.
        panel.context = contextFor(state, panel.content);
        if (panel.context != null and !self.holdsRows(state, panel)) panel.context = null;
        const content = identify(state, panel);
        // What comes up during playback crosses over (I2); the rest is there at once.
        const crosses = state.playing and state.notice == null and panel.content != .status;
        // Other rows than on screen, by the person's choice or for want of room, are there at once.
        const rearranged = if (self.last) |last| (last.panel.context == null) != (panel.context == null) or last.translation != state.translation else false;
        if (!crosses or rearranged) self.change_start = null;
        // On another output, or this one in another size, that rectangle means nothing.
        if (state.surface == null) self.endInterrupted();
        // Nothing to cross over from when the panel was not on screen.
        if (self.content != null and self.content != content and crosses and !rearranged) self.startChange(state, now);
        self.content = content;
        if (self.change_start) |start| panel.change = paint.progress(.line_change, start, now).value;

        const bar_gone = if (self.last) |last| last.panel.bar.? == 0 else true;
        if (bar_gone or state.surface == null) self.kept = null;
        panel.min_width = self.heldWidth(state);
        const cards = self.painter.prepareOn(&panel, state.where.area.width);
        const place = self.newPlace(state, panel, cards.card);
        const where: overlay.Place = .{ .anchor = place orelse state.where.anchor, .area = state.where.area };
        const spots = places.standing(where, cards, if (cards.leaving != null) self.startOn(where) else null, paint.barWidth(panel), self.kept orelse self.barUnderPointer(state));
        // The one card that is painted, blurred and hit, wherever a line change has it.
        const card = places.whole(spots.cardAt(panel.change));
        const bar = places.whole(paint.barArea(panel, spots).?);
        const surface = places.whole(spots.surface);

        panel.hovered = self.hoveredOn(state, surface, card, bar);
        const fading = self.showBar(&panel, state.menu, now);
        panel.pointed = self.pointedOn(state, panel, spots, surface);

        const label = if (state.menu or state.dragging) null else self.labels.name(panel, spots, state.where.area, self.language, state.dark);

        const layout: overlay.Layout = .{
            .surface = surface,
            .card = card,
            // Locked, only the lock takes the pointer (I6). The bar's place takes it only while the bar shows.
            .input = if (state.locked) .{ bar, null } else .{ card, if (panel.hovered or panel.bar.? > 0) places.reach(card, bar) else null },
            .place = if (state.trying) null else place,
        };
        const sweeping = state.notice == null and state.playing and state.view == .lyric and
            state.view.lyric.sung.from < state.view.lyric.sung.to and state.view.lyric.sung.fraction < 1;
        panel.sweeping = sweeping;
        const key = keyFor(state, panel, content, spots, layout.input, label);
        const moving = sweeping or fading or panel.change < 1;
        if (self.last) |last| {
            // What moved comes to rest in a picture of its own, and a surface that is nowhere
            // yet, or not any more, has nothing on it.
            if (!self.stale and !moving and !last.animate and layout.place == null and state.surface != null and std.meta.eql(last.key, key)) {
                self.lockSeen(now);
                return null;
            }
        }
        var frame: Frame = .{
            .panel = panel,
            .spots = spots,
            .layout = layout,
            .shapes = undefined,
            .shape_count = 0,
            .animate = moving,
            .label = label,
            .translation = state.translation,
            .key = key,
            .settled = if (state.trying) null else .{ .size = state.style.size, .context = state.context, .translation = state.translation, .where = state.where, .center = places.seenCenter(spots, panel.change) },
            .now = now,
        };
        addBlur(&frame);
        return frame;
    }

    /// Whether the bar has room above or below the card with its context rows, where that
    /// card would stand.
    fn holdsRows(self: *const Scene, state: State, panel: types.Panel) bool {
        const size: types.Size = .{ .width = 0, .height = paint.heightOf(panel) };
        const where: overlay.Place = .{ .anchor = self.newPlace(state, panel, size) orelse state.where.anchor, .area = state.where.area };
        const card = overlay.stand(where, size);
        return card.y >= paint.bar_room or card.y + @as(i32, @intCast(card.height)) + paint.bar_room <= where.area.height;
    }

    fn addBlur(frame: *Frame) void {
        const blur = paint.blurShapes(frame.panel, frame.spots);
        for ([_]?paint.Shape{ blur.card, blur.bar }) |shape| {
            const found = shape orelse continue;
            frame.shapes[frame.shape_count] = .{ .rect = places.whole(found), .radius = @round(found.radius) };
            frame.shape_count += 1;
        }
    }

    fn startChange(self: *Scene, state: State, now: f64) void {
        self.change_start = now;
        self.interrupted = null;
        const last = self.last orelse return;
        const surface = state.surface orelse return;
        if (last.panel.change < 1) self.interrupted = .{ .card = places.cardOnOutput(last.spots, last.panel.change, surface), .anchor = state.where.anchor };
    }

    /// The line that comes is there at once, where the panel's place has it.
    fn endInterrupted(self: *Scene) void {
        if (self.interrupted == null) return;
        self.interrupted = null;
        self.change_start = null;
    }

    /// The least width of the card while it tells its size: the one it had, grown
    /// with the size, so that it stays under the pointer that is turning the wheel.
    fn heldWidth(self: *Scene, state: State) f64 {
        const said = state.notice orelse {
            self.held_card = null;
            return 0;
        };
        if (said != .size) return 0;
        if (self.held_card == null) {
            const last = self.last orelse return 0;
            self.held_card = .{ .width = last.layout.card.width, .size = last.panel.style.size };
        }
        const held = self.held_card.?;
        return @as(f64, @floatFromInt(held.width)) * state.style.size / held.size;
    }

    /// Where the panel belongs when it takes another size or other rows: the centre one sees
    /// stays, until a side of the output moves it. A size from the bar's buttons leaves the
    /// card's side at the bar where it is instead of its middle's height; the wheel may have
    /// gone on from that size, about the middle it gave. Null when neither changed.
    fn newPlace(self: *const Scene, state: State, panel: types.Panel, card: types.Size) ?overlay.Point {
        const settled = self.settled orelse return null;
        if (settled.size == state.style.size and settled.context == state.context and settled.translation == state.translation) return null;
        var where = state.where;
        // Moved since that picture, the panel is on its way to the anchor.
        if (std.meta.eql(settled.where, where)) {
            const seen = settled.center;
            // The card stands on whole pixels, which must not add up to a slide.
            if (@abs(seen.x - where.anchor.x) > 1) where.anchor.x = seen.x;
            if (@abs(seen.y - where.anchor.y) > 1) where.anchor.y = seen.y;
        }
        if (self.by_bar) |size| if (self.last) |last| if (state.surface) |surface| {
            var pressed = panel;
            pressed.style.size = size;
            where.anchor.y = places.middleAtBar(last.spots, surface, paint.heightOf(pressed));
        };
        return overlay.seenAt(where, card);
    }

    /// Where the card was when the line change interrupted another, carried along by a drag.
    fn startOn(self: *const Scene, where: overlay.Place) ?paint.Rect {
        const start = self.interrupted orelse return null;
        var card = start.card;
        card.x = std.math.clamp(card.x + where.anchor.x - start.anchor.x, 0, @max(@as(f64, @floatFromInt(where.area.width)) - card.width, 0));
        card.y = std.math.clamp(card.y + where.anchor.y - start.anchor.y, 0, @max(@as(f64, @floatFromInt(where.area.height)) - card.height, 0));
        return card;
    }

    /// `frame` is on screen.
    pub fn presented(self: *Scene, frame: Frame) void {
        self.last = frame;
        self.settled = frame.settled orelse self.settled;
        if (frame.settled != null) self.by_bar = null;
        self.stale = false;
        self.lockSeen(frame.now);
    }

    fn lockSeen(self: *Scene, now: f64) void {
        if (self.told_lock == .unseen) self.told_lock = .{ .until = now + lock_shown_ms };
    }

    /// Draws the frame composed last.
    pub fn draw(self: *Scene, canvas: types.Canvas, frame: Frame) void {
        self.painter.draw(canvas, frame.panel, frame.spots);
    }

    /// Every locking counts, those of a hidden panel too, which is not composed.
    pub fn noteLock(self: *Scene, locked: bool) void {
        if (locked != self.locked) self.told_lock = if (locked) .unseen else .no;
        self.locked = locked;
    }

    /// Sets how much of the bar, or of the lock, shows in `panel` and returns whether it is fading.
    fn showBar(self: *Scene, panel: *types.Panel, menu: bool, now: f64) bool {
        self.noteLock(panel.locked);
        // Under the menu the bar shows as much as it did, and afterwards goes on from there.
        if (menu) if (self.last) |last| {
            self.held_bar = last.panel.bar;
            panel.bar = last.panel.bar;
            return false;
        };
        if (self.held_bar) |shown| if (self.fade) |*fade| {
            fade.start = now - (if (fade.rising) shown else 1 - shown) * paint.bar_fade_ms;
        };
        self.held_bar = null;
        const rising = if (self.fade) |fade| fade.rising else false;
        const unlocked = if (self.last) |last| last.panel.locked and !panel.locked else false;
        // The whole bar must not show only to go on fading in the lock's place.
        if (unlocked and !(panel.hovered and rising)) self.fade = null;
        const over: f64 = switch (self.told_lock) {
            .no => std.math.inf(f64),
            .unseen => -std.math.inf(f64),
            .until => |until| now - until,
        };
        const told = 1 - paint.progress(.bar_fade, 0, over).value;
        const amount = self.fadeTo(panel.hovered, told, now);
        panel.bar = @max(amount, told);
        if (over < 0) return false;
        return amount != @as(f32, if (panel.hovered) 1 else 0) or (over < paint.bar_fade_ms and amount < 1);
    }

    /// When the picture next changes by the scene's own doing, by the clock of
    /// `compose`. Null when it does not, or that time has come and a frame is awaited.
    pub fn due(self: *const Scene, now: Ms) ?Ms {
        if (self.told_lock != .until) return null;
        const until: Ms = @ceil(self.told_lock.until);
        return if (until > now) until else null;
    }

    /// Whether the pointer is where this frame takes it. It reaches the bar's place
    /// only through the input region, so only while the bar shows.
    fn hoveredOn(self: *const Scene, state: State, surface: overlay.Rect, card: overlay.Rect, bar: overlay.Rect) bool {
        if (state.menu) if (self.last) |last| return last.panel.hovered;
        const on = self.pointer orelse return false;
        // The surface may be about to move or change its size under a still pointer.
        const at = places.onSurface(on, state.surface orelse surface, surface);
        if (state.locked) return bar.contains(at);
        return card.contains(at) or places.reach(card, bar).contains(at);
    }

    /// How much of the bar shows at `now`.
    fn amountAt(self: *const Scene, now: f64) f32 {
        const fade = self.fade orelse return 0;
        const passed = paint.progress(.bar_fade, fade.start, now).value;
        return if (fade.rising) passed else 1 - passed;
    }

    /// Turns the fade toward `open` and returns how much of the bar the pointer shows at
    /// `now`. It takes over from a lock of which `told` shows by itself.
    fn fadeTo(self: *Scene, open: bool, told: f32, now: f64) f32 {
        const current = self.amountAt(now);
        const rising = if (self.fade) |fade| fade.rising else false;
        if (open != rising) {
            // To turn around half way, the new fade starts as far in the past as the old one had still to go.
            const done = if (open) @max(current, told) else 1 - current;
            self.fade = .{ .rising = open, .start = now - done * paint.bar_fade_ms };
        }
        return self.amountAt(now);
    }

    /// The bar with the pointer on it, which a new line leaves there and a drag does not.
    fn barUnderPointer(self: *const Scene, state: State) ?places.Kept {
        const last = self.last orelse return null;
        if (state.dragging or last.panel.bar.? == 0) return null;
        if (!places.whole(last.spots.bar).contains(self.pointer orelse return null)) return null;
        return .{ .middle = places.barKept(last.spots, state.surface orelse return null).middle };
    }

    /// The button to light up, of the picture being composed: the one under the pointer, or the
    /// held one while the pointer is on it.
    fn pointedOn(self: *const Scene, state: State, panel: types.Panel, spots: paint.Spots, surface: overlay.Rect) ?types.Pointed {
        if (state.menu) if (self.last) |last| return last.panel.pointed;
        if (!panel.hovered) return null;
        const at = places.onSurface(self.pointer.?, state.surface orelse surface, surface);
        const on = places.buttonOn(panel, spots, at) orelse return null;
        const held = self.held orelse return .{ .button = on };
        return if (on == held) .{ .button = on, .pressed = true } else null;
    }

    fn contentFor(self: *Scene, state: State) !types.Panel.Content {
        if (state.notice) |said| {
            const line = switch (said) {
                .adjustment => |ms| try text.adjustmentLine(self.gpa, &self.status, self.language, ms),
                .size => |size| try text.sizeLine(self.gpa, &self.status, self.language, @round(size)),
            };
            // In the place of the line or the song, in a card that stays as it is under the pointer.
            const second = switch (state.view) {
                .lyric => |lyric| lyric.translation != null,
                .song, .searching, .no_lyrics, .offline => |song| !song.single,
                else => return .{ .status = .{ .text = line, .told = true, .single = !state.translation } },
            };
            // As sung, or it would be as dim as the words still to come.
            return .{ .lyric = .{ .text = line, .sung = .{ .to = line.len, .fraction = 1 }, .translation = if (second) "" else null } };
        }
        return switch (state.view) {
            .waiting => .{ .status = .{ .text = text.get(self.language, .waiting), .single = !state.translation } },
            .song => |song| .{ .song = try self.songCard(song, if (song.countdown) |seconds| .{ .seconds = seconds } else null) },
            .searching => |song| .{ .song = try self.songCard(song, .{ .state = .searching }) },
            .no_lyrics => |song| .{ .song = try self.songCard(song, .{ .state = .no_lyrics }) },
            .offline => |song| .{ .song = try self.songCard(song, .{ .state = .offline }) },
            .lyric => |lyric| .{ .lyric = .{ .text = lyric.text, .sung = lyric.sung, .translation = lyric.translation } },
        };
    }

    /// The song's name, and the note apart from what a long name must not push off.
    fn songCard(self: *Scene, song: session.Song, note: ?text.Note) !types.Panel.Card {
        const artist: []const u8 = if (song.single) "" else song.artist;
        var row: types.Panel.Status = .{ .text = if (song.single) song.title else artist };
        if (note) |said| {
            const apart = row.text.len > 0;
            row.tail = try text.noteLine(self.gpa, &self.status, self.language, apart, said);
            // Three digits, more than any wait.
            if (said == .seconds) row.widest = try text.noteLine(self.gpa, &self.countdown, self.language, apart, .{ .seconds = 888 });
        }
        return if (song.single) .{ .title = row } else .{ .title = .{ .text = song.title }, .below = row };
    }
};

/// When the picture next changes by itself, by the clock of `now`. What goes on under a
/// notice is not seen before the notice ends.
pub fn nextSeen(shown: session.Shown, notice: ?session.Notice, now: Ms) ?Ms {
    return if (notice) |told| now + told.left else shown.due;
}

/// What the picture of `panel` depends on.
fn keyFor(state: State, panel: types.Panel, content: u64, spots: paint.Spots, input: overlay.Input, label: ?labels.Label) Key {
    var picture = spots;
    picture.surface = .{ .x = 0, .y = 0, .width = spots.surface.width, .height = spots.surface.height };
    return .{
        .content = content,
        .countdown = if (panel.content == .song and state.view == .song) state.view.song.countdown else null,
        .sung = if (panel.content == .lyric) panel.content.lyric.sung else .{},
        .bar = panel.bar.?,
        .locked = panel.locked,
        .pointed = panel.pointed,
        .blurred = panel.blurred,
        .spots = picture,
        .input = input,
        .style = panel.style,
        .label = label,
    };
}

/// The lines beside the one shown, empty for what is no line. Null when the person shows none.
fn contextFor(state: State, content: types.Panel.Content) ?types.Panel.Context {
    if (!state.context) return null;
    if (state.notice != null or content != .lyric) return .{};
    return .{ .previous = state.view.lyric.previous, .next = state.view.lyric.next };
}

test {
    _ = @import("tests.zig");
    _ = @import("context_tests.zig");
    _ = @import("menu_tests.zig");
    _ = @import("lines_tests.zig");
    _ = @import("bar_tests.zig");
}
