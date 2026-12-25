//! What the settings window shows: its own copy of the program's state, which every state from
//! the program replaces, except for the value that the pointer holds.

const link = @import("link");
const preferences = @import("preferences");
const connection = @import("connection.zig");
const Change = @import("slider.zig").Change;

pub const Choices = struct {
    link: *connection.Connection,
    told: connection.Message,
    /// The strings are those of `told`.
    shown: link.State,
    /// The change that the pointer is making, as it is sent when it is let go.
    held: ?link.ToProgram = null,

    /// Takes over `told`, which holds a `state`.
    pub fn init(program: *connection.Connection, told: connection.Message) Choices {
        return .{ .link = program, .told = told, .shown = told.value.state };
    }

    pub fn deinit(self: *Choices) void {
        self.told.deinit();
    }

    /// Shows a newer state, which it takes over.
    pub fn take(self: *Choices, told: connection.Message) void {
        self.told.deinit();
        self.told = told;
        self.shown = told.value.state;
        self.keepHeld();
    }

    /// `put` for one of `preferences.Settings`.
    pub fn change(self: *Choices, value: preferences.Change, how: Change) void {
        self.put(.{ .change = .{ .change = value, .commit = true } }, how);
    }

    /// Shows what a control has changed and tells the program.
    pub fn put(self: *Choices, message: link.ToProgram, how: Change) void {
        switch (how) {
            .none => return,
            .set => self.link.send(message),
            .moving => {
                self.held = message;
                // KWin's settings are written for every value, so it hears only the last one.
                if (message == .change) self.link.send(.{ .change = .{ .change = message.change.change, .commit = false } });
            },
        }
        self.show(message);
        self.keepHeld();
    }

    /// Ends a drag, wherever its control is by now. The controls only tell that it moves.
    pub fn letGo(self: *Choices) void {
        const held = self.held orelse return;
        self.held = null;
        self.link.send(held);
    }

    /// Whether KWin's strength can be set, and has an effect on the panel.
    pub fn strengthWorks(self: *const Choices) bool {
        return self.shown.blurs and self.shown.settings.material != .clear and self.shown.blur_strength != null;
    }

    fn keepHeld(self: *Choices) void {
        const held = self.held orelse return;
        if (held == .blur_strength and !self.strengthWorks()) self.held = null else self.show(held);
    }

    fn show(self: *Choices, message: link.ToProgram) void {
        switch (message) {
            .change => |asked| switch (asked.change) {
                inline else => |value, setting| @field(self.shown.settings, @tagName(setting)) = value,
            },
            .output => |name| self.shown.output = name,
            .lock => |on| self.shown.locked = on,
            .autostart => |on| self.shown.autostart = on,
            .blur_strength => |strength| self.shown.blur_strength = strength,
            // Nothing of the window shows the place.
            .reset_position => {},
            // No control of the settings sends another one.
            else => unreachable,
        }
    }
};
