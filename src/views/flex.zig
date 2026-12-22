const std = @import("std");

const blueprint = @import("../blueprint.zig");
const Change = blueprint.Change;
const Children = blueprint.Children;
const Set = blueprint.Set;
const flex_zig = @import("flex.zig");
const geometry = @import("../geometry.zig");
const Constraint = geometry.Constraint;
const Extent = geometry.Extent;
const pass = @import("../layout.zig");
const Box = pass.Box;
const modifiers = @import("../modifiers.zig");
const Runtime = @import("../runtime.zig").Runtime;

pub const Axis = enum {
    horizontal,
    vertical,
};

pub const MainAlign = enum {
    between,
    center,
    end,
    start,
};

pub const CrossAlign = enum {
    center,
    end,
    start,
    stretch,
};

pub const Values = struct {
    gap: f32 = 0,
    main: MainAlign = .start,
    cross: CrossAlign = .start,
};

const Line = struct {
    base: [*]u8,
    slots: []const pass.Slot,
    axis: Axis,
    values: Values,

    fn mainOf(self: Line, size: Extent) f32 {
        return if (self.axis == .horizontal) size.width else size.height;
    }

    fn crossOf(self: Line, size: Extent) f32 {
        return if (self.axis == .horizontal) size.height else size.width;
    }

    fn extent(self: Line, along: f32, across: f32) Extent {
        if (self.axis == .horizontal) {
            return .{
                .width = along,
                .height = across,
            };
        }

        return .{
            .width = across,
            .height = along,
        };
    }

    fn node(self: Line, slot: pass.Slot) *anyopaque {
        return @ptrCast(self.base + slot.node);
    }

    fn box(self: Line, slot: pass.Slot) *Box {
        return @ptrCast(@alignCast(self.base + slot.box));
    }

    fn flexOf(self: Line, slot: pass.Slot) f32 {
        const ask = slot.flex orelse return 0;

        return ask(self.node(slot));
    }

    fn isAbsent(self: Line, slot: pass.Slot) bool {
        const ask = slot.absent orelse return false;

        return ask(self.node(slot));
    }

    fn gaps(self: Line) f32 {
        var shown: usize = 0;
        for (self.slots) |slot| {
            if (!self.isAbsent(slot)) shown += 1;
        }

        return self.values.gap * @as(f32, @floatFromInt(@max(shown, 1) - 1));
    }

    fn limits(self: Line, constraint: Constraint, min: f32, max: f32) Constraint {
        const across = self.crossOf(constraint.max);
        const stretched = self.values.cross == .stretch and !std.math.isInf(across);

        return .{
            .min = self.extent(min, if (stretched) across else 0),
            .max = self.extent(max, across),
        };
    }

    fn measure(self: Line, rt: *Runtime, constraint: Constraint) Extent {
        const space = self.mainOf(constraint.max);
        const bounded = !std.math.isInf(space);
        var used = self.gaps();
        var across: f32 = 0;
        var factors: f32 = 0;

        for (self.slots) |slot| {
            const factor = self.flexOf(slot);

            if (factor > 0) {
                factors += factor;
            } else {
                const within = self.limits(constraint, 0, geometry.inf);
                const size = slot.measure(self.node(slot), rt, within);
                used += self.mainOf(size);
                across = @max(across, self.crossOf(size));
            }
        }

        const free = if (bounded) @max(0, space - used) else 0;

        for (self.slots) |slot| {
            const factor = self.flexOf(slot);
            if (factor <= 0) continue;

            const share = free * factor / factors;
            const within = self.limits(constraint, share, share);
            const size = slot.measure(self.node(slot), rt, within);
            used += self.mainOf(size);
            across = @max(across, self.crossOf(size));
        }

        const limit = self.crossOf(constraint.max);
        if (self.values.cross == .stretch and !std.math.isInf(limit))
            across = limit;

        const along = if (bounded and (factors > 0 or self.values.main != .start)) space else used;

        return constraint.constrain(self.extent(along, across));
    }

    fn layout(self: Line, size: Extent) void {
        var used = self.gaps();
        var shown: usize = 0;

        for (self.slots) |slot| {
            if (self.isAbsent(slot)) continue;

            used += self.mainOf(self.box(slot).size);
            shown += 1;
        }

        const extra = @max(0, self.mainOf(size) - used);
        var along: f32 = switch (self.values.main) {
            .between, .start => 0,
            .center => extra / 2,
            .end => extra,
        };
        const step = if (self.values.main == .between and shown > 1)
            self.values.gap + extra / @as(f32, @floatFromInt(shown - 1))
        else
            self.values.gap;

        for (self.slots) |slot| {
            const child = self.box(slot);
            const free = self.crossOf(size) - self.crossOf(child.size);
            const across: f32 = switch (self.values.cross) {
                .start, .stretch => 0,
                .center => free / 2,
                .end => free,
            };
            const offset = self.extent(along, across);

            child.at = .{
                .x = offset.width,
                .y = offset.height,
            };
            if (!self.isAbsent(slot)) along += self.mainOf(child.size) + step;
        }
    }
};

pub fn Node(Inner: type, comptime axis: Axis) type {
    return struct {
        box: Box = .{},
        values: Values = .{},
        children: Inner,

        const Self = @This();

        const slots = pass.slotsOf(Self);

        fn line(self: *Self) Line {
            return .{
                .base = @ptrCast(self),
                .slots = &slots,
                .axis = axis,
                .values = self.values,
            };
        }

        pub fn measure(self: *Self, rt: *Runtime, constraint: Constraint) Extent {
            return self.line().measure(rt, constraint);
        }

        pub fn layout(self: *Self) void {
            self.line().layout(self.box.size);
        }
    };
}

pub fn Flex(Inner: type, Marks: type, comptime axis: Axis) type {
    return struct {
        values: flex_zig.Values = .{},
        children: Inner,

        const Self = @This();

        pub const kind: blueprint.Kind = .view;
        pub const Values = flex_zig.Values;
        pub const Bound: type = Marks;
        pub const effects = .{
            .gap = Change.measure,
            .main = Change.measure,
            .cross = Change.measure,
        };
        pub const Node: type = flex_zig.Node(blueprint.Nodes(Inner), axis);

        pub fn Rebind(Next: type) type {
            return Flex(Inner, Next, axis);
        }

        pub fn gap(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "gap") {
            return blueprint.set(self, "gap", value);
        }

        pub fn main(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "main") {
            return blueprint.set(self, "main", value);
        }

        pub fn cross(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "cross") {
            return blueprint.set(self, "cross", value);
        }

        pub const apply = modifiers.apply;
        pub const bg = modifiers.bg;
        pub const clip = modifiers.clip;
        pub const cover = modifiers.cover;
        pub const flex = modifiers.flex;
        pub const frame = modifiers.frame;
        pub const offset = modifiers.offset;
        pub const onDrop = modifiers.onDrop;
        pub const onHover = modifiers.onHover;
        pub const onInput = modifiers.onInput;
        pub const onKey = modifiers.onKey;
        pub const onPointer = modifiers.onPointer;
        pub const onShortcut = modifiers.onShortcut;
        pub const onSize = modifiers.onSize;
        pub const onTap = modifiers.onTap;
        pub const onWheel = modifiers.onWheel;
        pub const opacity = modifiers.opacity;
        pub const padding = modifiers.padding;
        pub const scale = modifiers.scale;
    };
}

fn Plain(Given: type, comptime axis: Axis) type {
    return Flex(Children(Given), blueprint.Unbound(Values), axis);
}

pub fn row(children: anytype) Plain(@TypeOf(children), .horizontal) {
    return .{ .children = blueprint.children(children) };
}

pub fn column(children: anytype) Plain(@TypeOf(children), .vertical) {
    return .{ .children = blueprint.children(children) };
}
