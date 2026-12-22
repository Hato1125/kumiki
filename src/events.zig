const std = @import("std");

const geometry = @import("geometry.zig");
const Point = geometry.Point;
const input = @import("input.zig");
const Runtime = @import("runtime.zig").Runtime;

const click_interval = 0.4;
const click_slop: f32 = 4;

pub const Pointing = enum {
    moved,
    still,
};

const FocusChange = enum {
    gained,
    lost,
};

pub const EntryKind = enum {
    component,
    drop,
    hover,
    input,
    key,
    pointer,
    shortcut,
    size,
    tap,
    wheel,

    pub fn of(kind: input.HandlerKind) EntryKind {
        return switch (kind) {
            .drop => .drop,
            .hover => .hover,
            .input => .input,
            .key => .key,
            .pointer => .pointer,
            .shortcut => .shortcut,
            .size => .size,
            .tap => .tap,
            .wheel => .wheel,
        };
    }

    fn takesFocus(self: EntryKind) bool {
        return self == .tap or self == .key or self == .input;
    }
};

pub const Focus = struct {
    on: bool,
    visible: bool,
};

pub const Signal = union(enum) {
    event: input.Event,
    focused: Focus,
    hovered: bool,
    pressed: bool,
};

pub const Entry = struct {
    node: usize,
    kind: EntryKind,
    region: *anyopaque,
    origin: Point = .{},
    chord: ?input.Chord = null,
    send: *const fn (*anyopaque, *Runtime, Signal) bool,

    fn eql(self: Entry, other: Entry) bool {
        return self.node == other.node and
            self.kind == other.kind and
            self.send == other.send;
    }
};

pub const Trail = struct {
    entries: [96]Entry = undefined,
    len: usize = 0,
    covered: bool = false,

    pub fn push(self: *Trail, entry: Entry) void {
        if (self.len == self.entries.len) return;

        self.entries[self.len] = entry;
        self.len += 1;
    }

    pub fn slice(self: *const Trail) []const Entry {
        return self.entries[0..self.len];
    }

    fn has(self: *const Trail, wanted: Entry) bool {
        for (self.slice()) |entry|
            if (entry.eql(wanted)) return true;

        return false;
    }

    fn holds(self: *const Trail, node: usize) bool {
        for (self.slice()) |entry|
            if (entry.node == node) return true;

        return false;
    }

    fn forget(self: *Trail, region: *anyopaque) void {
        var kept: usize = 0;
        for (self.slice()) |entry| {
            if (entry.region == region) continue;

            self.entries[kept] = entry;
            kept += 1;
        }
        self.len = kept;
    }
};

pub const Stops = struct {
    nodes: [256]usize = undefined,
    len: usize = 0,

    pub fn push(self: *Stops, node: usize) void {
        if (self.len == self.nodes.len) return;
        if (self.len > 0 and self.nodes[self.len - 1] == node) return;

        self.nodes[self.len] = node;
        self.len += 1;
    }
};

pub const Probe = struct {
    root: *anyopaque,
    hit: *const fn (*anyopaque, *Runtime, Point, *Trail) void,
    trace: *const fn (*anyopaque, *Runtime, usize, *Trail) void,
    stops: *const fn (*anyopaque, *Runtime, *Stops) void,
    global: *const fn (*anyopaque, *Runtime, input.KeyPress) bool,
};

pub const Events = struct {
    probe: ?Probe = null,
    pointer: ?Point = null,
    hover: Trail = .{},
    focus: Trail = .{},
    focused: ?usize = null,
    pressed: Trail = .{},
    tapping: ?Entry = null,
    held: ?Entry = null,
    held_by: input.Button = .left,
    down: bool = false,
    // Set when a handler began a drag to another program, until the handlers
    // are done.
    dragged_out: bool = false,
    keyboard: bool = false,
    wanted: ?usize = null,
    last_press: input.Pointer = .{
        .phase = .down,
        .time = -std.math.inf(f64),
    },
    active: bool = true,

    fn runtime(self: *Events) *Runtime {
        return @alignCast(@fieldParentPtr("events", self));
    }

    fn send(self: *Events, entry: Entry, signal: Signal) bool {
        const rt = self.runtime();
        rt.in_handler = true;
        defer rt.in_handler = false;

        return entry.send(entry.region, rt, signal);
    }

    fn offer(self: *Events, trail: *const Trail, event: input.Event) ?Entry {
        const wanted = EntryKind.of(std.meta.activeTag(event));

        // A handler may change the trail, so the offer goes over a copy.
        const entries = trail.*;
        for (entries.slice()) |entry| {
            if (entry.kind != wanted) continue;
            if (self.send(entry, .{ .event = localized(event, entry) })) return entry;
        }

        return null;
    }

    pub fn forget(self: *Events, region: *anyopaque) void {
        self.hover.forget(region);
        self.pressed.forget(region);
        self.focus.forget(region);

        if (self.tapping) |entry| {
            if (entry.region == region) self.tapping = null;
        }
        if (self.held) |entry| {
            if (entry.region == region) self.held = null;
        }

        if (self.focused != null and (self.focus.len == 0 or self.focus.entries[0].node != self.focused.?))
            self.setFocus(null);
    }

    pub fn refreshHover(self: *Events, pointer: Pointing) void {
        const probe = self.probe orelse return;
        var next: Trail = .{};
        if (self.pointer) |at| probe.hit(probe.root, self.runtime(), at, &next);

        const before = self.hover;
        self.hover = next;

        for (before.slice()) |entry| {
            if (next.has(entry)) continue;

            switch (entry.kind) {
                .component => _ = self.send(entry, .{ .hovered = false }),
                .hover => _ = self.send(entry, .{ .event = .{ .hover = .{
                    .phase = .leave,
                } } }),
                else => {},
            }
        }

        const at = self.pointer orelse return;
        for (next.slice()) |entry| {
            const stayed = before.has(entry);

            switch (entry.kind) {
                .component => if (!stayed) {
                    _ = self.send(entry, .{ .hovered = true });
                },
                .hover => if (!stayed or pointer == .moved) {
                    _ = self.send(entry, .{ .event = .{ .hover = .{
                        .phase = if (stayed) .move else .enter,
                        .at = at.minus(entry.origin),
                    } } });
                },
                else => {},
            }
        }
    }

    pub fn pointerMoved(self: *Events, at: ?Point) void {
        self.move(at);
        self.endDraggedOut();
    }

    fn move(self: *Events, at: ?Point) void {
        self.pointer = at;
        self.refreshHover(.moved);

        const position = at orelse return;
        const moved: input.Event = .{ .pointer = .{
            .phase = .move,
            .button = self.held_by,
            .down = self.down,
            .at = position,
            .outside = self.isOutside(position),
        } };

        if (self.held) |entry| {
            _ = self.send(entry, .{ .event = localized(moved, entry) });

            return;
        }

        const taker = self.offer(&self.hover, moved) orelse return;
        if (!self.down) return;

        self.held = taker;
        self.tapping = null;
        self.release();
    }

    pub fn button(self: *Events, given: input.Pointer) void {
        var pressed = given;
        pressed.outside = self.isOutside(pressed.at);
        self.pointer = pressed.at;
        self.refreshHover(.still);

        if (pressed.phase == .down)
            self.buttonDown(pressed)
        else
            self.buttonUp(pressed);
        self.endDraggedOut();
    }

    fn isOutside(self: *Events, at: Point) bool {
        const size = self.runtime().window;

        return at.x < 0 or
            at.y < 0 or
            at.x >= size.width or
            at.y >= size.height;
    }

    fn endDraggedOut(self: *Events) void {
        if (!self.dragged_out) return;

        self.dragged_out = false;
        self.cancel();
    }

    fn buttonDown(self: *Events, given: input.Pointer) void {
        if (self.down) return;

        var pressed = given;
        pressed.clicks = if (self.follows(pressed)) self.last_press.clicks +| 1 else 1;
        self.last_press = pressed;

        self.down = true;
        self.held_by = pressed.button;
        const left = pressed.button == .left;
        if (left) {
            self.keyboard = false;
            for (self.hover.slice()) |entry| {
                if (!entry.kind.takesFocus()) continue;

                self.setFocus(entry.node);
                break;
            }
        }

        self.held = self.offer(&self.hover, .{ .pointer = pressed });
        if (self.held != null or !left) return;

        for (self.hover.slice()) |entry| {
            if (entry.kind == .tap and self.tapping == null) self.tapping = entry;
            if (entry.kind != .component) continue;

            self.pressed.push(entry);
            _ = self.send(entry, .{ .pressed = true });
        }
    }

    fn follows(self: *const Events, pressed: input.Pointer) bool {
        const last = self.last_press;
        const way = pressed.at.minus(last.at);

        return pressed.button == last.button and
            pressed.time - last.time < click_interval and
            @max(@abs(way.x), @abs(way.y)) < click_slop;
    }

    fn release(self: *Events) void {
        const pressed = self.pressed;
        self.pressed.len = 0;
        for (pressed.slice()) |entry| _ = self.send(entry, .{ .pressed = false });
    }

    fn buttonUp(self: *Events, released: input.Pointer) void {
        if (!self.down or released.button != self.held_by) return;

        self.down = false;
        if (self.held) |entry| {
            self.held = null;
            _ = self.send(entry, .{ .event = localized(.{ .pointer = released }, entry) });

            return;
        }
        if (released.button != .left) return;

        self.release();
        const target = self.tapping orelse return;
        self.tapping = null;
        if (!self.hover.has(target)) return;

        const entries = self.hover;
        var reached = false;
        for (entries.slice()) |entry| {
            if (entry.eql(target)) reached = true;
            if (!reached or entry.kind != .tap) continue;

            const tap: input.Event = .{ .tap = .{
                .at = released.at,
                .clicks = self.last_press.clicks,
            } };
            if (self.send(entry, .{ .event = localized(tap, entry) })) return;
        }
    }

    pub fn wheel(self: *Events, turned: input.Wheel) void {
        self.pointer = turned.at;
        self.refreshHover(.still);
        _ = self.offer(&self.hover, .{ .wheel = turned });
    }

    pub fn text(self: *Events, typed: input.TextInput) void {
        _ = self.offer(&self.focus, .{ .input = typed });
    }

    pub fn isTyping(self: *const Events) bool {
        const focused = self.focused orelse return false;

        for (self.focus.slice()) |entry|
            if (entry.kind == .input and entry.node == focused) return true;

        return false;
    }

    pub fn key(self: *Events, press: input.KeyPress) void {
        if (press.phase != .up and !press.key.isModifier()) self.useKeyboard();

        if (self.offer(&self.focus, .{ .key = press }) != null) return;
        if (press.phase == .up) return;
        if (self.shortcut(press)) return;

        // The view with the focus takes Enter and Space before the shortcuts
        // of the whole window.
        const pressed = press.key;
        const taps = (pressed == .enter or pressed == .space) and !self.isTyping();
        if (taps and self.offer(&self.focus, .{ .tap = .{ .from_keyboard = true } }) != null) return;
        if (self.global(press)) return;

        if (pressed == .escape) {
            self.setFocus(null);
        } else if (pressed == .tab) {
            self.moveFocus(press.modifiers.shift);
        }
    }

    fn shortcut(self: *Events, press: input.KeyPress) bool {
        const entries = self.focus;
        for (entries.slice()) |entry| {
            const chord = entry.chord orelse continue;
            if (chord.global or !chord.matches(press)) continue;
            if (self.send(entry, .{ .event = .shortcut })) return true;
        }

        return false;
    }

    fn global(self: *Events, press: input.KeyPress) bool {
        const probe = self.probe orelse return false;
        const rt = self.runtime();
        rt.in_handler = true;
        defer rt.in_handler = false;

        return probe.global(probe.root, rt, press);
    }

    fn moveFocus(self: *Events, backward: bool) void {
        const probe = self.probe orelse return;
        var stops: Stops = .{};
        probe.stops(probe.root, self.runtime(), &stops);
        if (stops.len == 0) return;

        const nodes = stops.nodes[0..stops.len];
        const current = if (self.focused) |focused|
            std.mem.findScalar(usize, nodes, focused)
        else
            null;
        const index = current orelse {
            return self.setFocus(if (backward) nodes[nodes.len - 1] else nodes[0]);
        };
        const next = if (backward)
            (index + nodes.len - 1) % nodes.len
        else
            (index + 1) % nodes.len;

        self.setFocus(nodes[next]);
    }

    fn useKeyboard(self: *Events) void {
        if (self.keyboard) return;

        self.keyboard = true;

        self.announce(&self.focus, .gained);
    }

    fn announce(self: *Events, trail: *const Trail, change: FocusChange) void {
        const on = change == .gained;
        const entries = trail.*;
        for (entries.slice()) |entry| {
            if (entry.kind != .component) continue;

            _ = self.send(entry, .{ .focused = .{
                .on = on,
                .visible = on and self.keyboard,
            } });
        }
    }

    pub fn focusWanted(self: *Events) void {
        const wanted = self.wanted orelse return;
        self.wanted = null;
        const probe = self.probe orelse return;
        var stops: Stops = .{};
        probe.stops(probe.root, self.runtime(), &stops);

        for (stops.nodes[0..stops.len]) |node| {
            var trail: Trail = .{};
            probe.trace(probe.root, self.runtime(), node, &trail);
            if (trail.holds(wanted)) return self.setFocus(node);
        }
    }

    pub fn setFocus(self: *Events, target: ?usize) void {
        if (target == self.focused) return;

        var next: Trail = .{};
        if (target) |node| {
            const probe = self.probe orelse return;
            probe.trace(probe.root, self.runtime(), node, &next);
        }

        const before = self.focus;
        self.focus = next;
        self.focused = if (next.len > 0) target else null;

        var left: Trail = .{};
        for (before.slice()) |entry|
            if (!next.has(entry)) left.push(entry);

        self.announce(&left, .lost);
        self.announce(&self.focus, .gained);
        self.runtime().wants_frame = true;
    }

    pub fn activate(self: *Events, active: bool) void {
        if (active == self.active) return;

        self.active = active;
        if (!active) self.cancel();
    }

    // Lets go of a pointer that is held, because its release may never arrive.
    fn cancel(self: *Events) void {
        self.down = false;

        if (self.held) |entry| {
            self.held = null;
            _ = self.send(entry, .{ .event = .{ .pointer = .{
                .phase = .cancel,
                .button = self.held_by,
            } } });
        }
        self.tapping = null;
        self.release();
    }
};

fn localized(event: input.Event, entry: Entry) input.Event {
    var local = event;

    switch (local) {
        .drop => |*dropped| dropped.at = dropped.at.minus(entry.origin),
        .hover => |*hovered| hovered.at = hovered.at.minus(entry.origin),
        .pointer => |*pointed| pointed.at = pointed.at.minus(entry.origin),
        .tap => |*tapped| tapped.at = tapped.at.minus(entry.origin),
        .wheel => |*turned| turned.at = turned.at.minus(entry.origin),
        .input, .key, .shortcut, .size => {},
    }

    return local;
}
