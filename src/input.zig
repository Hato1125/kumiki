const std = @import("std");

const geometry = @import("geometry.zig");
const Extent = geometry.Extent;
const Point = geometry.Point;

pub const Key = enum {
    a,
    alt,
    arrow_down,
    arrow_left,
    arrow_right,
    arrow_up,
    b,
    backspace,
    c,
    ctrl,
    d,
    delete,
    digit_0,
    digit_1,
    digit_2,
    digit_3,
    digit_4,
    digit_5,
    digit_6,
    digit_7,
    digit_8,
    digit_9,
    e,
    end,
    enter,
    equal,
    escape,
    f,
    f1,
    f10,
    f11,
    f12,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    g,
    global,
    h,
    home,
    i,
    insert,
    j,
    k,
    l,
    m,
    minus,
    n,
    o,
    other,
    p,
    page_down,
    page_up,
    plus,
    q,
    r,
    s,
    shift,
    space,
    super,
    t,
    tab,
    u,
    v,
    w,
    x,
    y,
    z,

    pub fn isModifier(self: Key) bool {
        return self == .alt or self == .ctrl or self == .shift or self == .super;
    }

    pub fn ofCharacter(character: u21) Key {
        const lower = switch (character) {
            'A'...'Z' => character + ('a' - 'A'),
            else => character,
        };

        return switch (lower) {
            'a'...'z' => letters[lower - 'a'],
            '0'...'9' => digits[lower - '0'],
            ' ' => .space,
            '+' => .plus,
            '-' => .minus,
            '=' => .equal,
            else => .other,
        };
    }

    const letters = [_]Key{
        .a, .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m,
        .n, .o, .p, .q, .r, .s, .t, .u, .v, .w, .x, .y, .z,
    };
    const digits = [_]Key{
        .digit_0, .digit_1, .digit_2, .digit_3, .digit_4,
        .digit_5, .digit_6, .digit_7, .digit_8, .digit_9,
    };
};

pub const Modifiers = struct {
    alt: bool = false,
    ctrl: bool = false,
    shift: bool = false,
    super: bool = false,

    pub fn eql(self: Modifiers, other: Modifiers) bool {
        return self.alt == other.alt and
            self.ctrl == other.ctrl and
            self.shift == other.shift and
            self.super == other.super;
    }
};

pub const KeyPhase = enum {
    down,
    repeat,
    up,
};

pub const KeyPress = struct {
    key: Key,
    character: ?u21 = null,
    modifiers: Modifiers = .{},
    phase: KeyPhase = .down,
};

pub const Chord = struct {
    key: Key,
    modifiers: Modifiers = .{},
    global: bool = false,

    pub fn of(comptime keys: anytype) Chord {
        var chord: ?Chord = null;
        var modifiers: Modifiers = .{};
        var global = false;

        for (0..keys.len) |index| {
            const key: Key = keys[index];

            if (key.isModifier()) {
                @field(modifiers, @tagName(key)) = true;
            } else if (key == .global) {
                global = true;
            } else {
                if (chord != null)
                    @compileError("a shortcut has one key besides the modifiers");

                chord = .{ .key = key };
            }
        }

        var found = chord orelse @compileError(
            "a shortcut needs a key besides the modifiers",
        );
        found.modifiers = modifiers;
        found.global = global;

        return found;
    }

    pub fn matches(self: Chord, press: KeyPress) bool {
        return press.key == self.key and press.modifiers.eql(self.modifiers);
    }
};

pub const Button = enum {
    back,
    forward,
    left,
    middle,
    other,
    right,
};

pub const Tap = struct {
    at: Point = .{},
    clicks: u8 = 0,
    from_keyboard: bool = false,
};

pub const PointerPhase = enum {
    cancel,
    down,
    move,
    up,
};

pub const Pointer = struct {
    phase: PointerPhase,
    button: Button = .left,
    down: bool = false,
    at: Point = .{},
    // Of the window, which a held pointer can leave.
    outside: bool = false,
    modifiers: Modifiers = .{},
    time: f64 = 0,
    clicks: u8 = 1,
};

pub const Wheel = struct {
    x: f32 = 0,
    y: f32 = 0,
    at: Point = .{},
    lines: bool = false,
    modifiers: Modifiers = .{},
};

pub const HoverPhase = enum {
    enter,
    leave,
    move,
};

pub const Hover = struct {
    phase: HoverPhase,
    at: Point = .{},
};

pub const Range = struct {
    start: usize = 0,
    end: usize = 0,
};

// `text` is only valid while the handler runs.
pub const TextInput = struct {
    text: []const u8,
    composing: bool = false,
    cursor: ?Range = null,
};

pub const DropKind = enum {
    file,
    text,
};

pub const Drop = struct {
    kind: DropKind,
    data: []const u8,
    at: Point = .{},
};

pub const HandlerKind = enum {
    drop,
    hover,
    input,
    key,
    pointer,
    shortcut,
    size,
    tap,
    wheel,
};

pub fn EventOf(comptime kind: HandlerKind) type {
    return switch (kind) {
        .drop => Drop,
        .hover => Hover,
        .input => TextInput,
        .key => KeyPress,
        .pointer => Pointer,
        .shortcut => void,
        .size => Extent,
        .tap => Tap,
        .wheel => Wheel,
    };
}

pub const Event = union(HandlerKind) {
    drop: Drop,
    hover: Hover,
    input: TextInput,
    key: KeyPress,
    pointer: Pointer,
    shortcut,
    size: Extent,
    tap: Tap,
    wheel: Wheel,
};

test "a chord is built from keys" {
    const chord = comptime Chord.of(.{
        .ctrl,
        .shift,
        .s,
    });

    try std.testing.expect(chord.matches(.{
        .key = .s,
        .modifiers = .{
            .ctrl = true,
            .shift = true,
        },
    }));
    try std.testing.expect(!chord.matches(.{
        .key = .s,
        .modifiers = .{ .ctrl = true },
    }));
    try std.testing.expectEqual(Key.q, Key.ofCharacter('Q'));
}
