const blueprint = @import("../blueprint.zig");
const Change = blueprint.Change;
const Children = blueprint.Children;
const Set = blueprint.Set;
const geometry = @import("../geometry.zig");
const Alignment = geometry.Alignment;
const Constraint = geometry.Constraint;
const Extent = geometry.Extent;
const pass = @import("../layout.zig");
const Box = pass.Box;
const modifiers = @import("../modifiers.zig");
const Runtime = @import("../runtime.zig").Runtime;
const stack_zig = @import("stack.zig");

pub const Values = struct {
    alignment: Alignment = .center,
};

pub fn Node(Inner: type) type {
    return struct {
        box: Box = .{},
        values: Values = .{},
        children: Inner,

        const Self = @This();

        pub fn measure(self: *Self, rt: *Runtime, constraint: Constraint) Extent {
            var size: Extent = .{};

            inline for (0..self.children.len) |i| {
                const child = pass.measure(
                    &self.children[i],
                    rt,
                    constraint.loosen(),
                );
                size = .{
                    .width = @max(size.width, child.width),
                    .height = @max(size.height, child.height),
                };
            }

            return constraint.constrain(size);
        }

        pub fn layout(self: *Self) void {
            inline for (0..self.children.len) |i| {
                const box = pass.boxOf(&self.children[i]);
                box.at = self.values.alignment.place(self.box.size, box.size);
            }
        }
    };
}

pub fn Stack(Inner: type, Marks: type) type {
    return struct {
        values: stack_zig.Values = .{},
        children: Inner,

        const Self = @This();

        pub const kind: blueprint.Kind = .view;
        pub const Values = stack_zig.Values;
        pub const Bound: type = Marks;
        pub const effects = .{ .alignment = Change.measure };
        pub const Node: type = stack_zig.Node(blueprint.Nodes(Inner));

        pub fn Rebind(Next: type) type {
            return Stack(Inner, Next);
        }

        pub fn alignment(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "alignment") {
            return blueprint.set(self, "alignment", value);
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

pub fn stack(
    children: anytype,
) Stack(Children(@TypeOf(children)), blueprint.Unbound(Values)) {
    return .{ .children = blueprint.children(children) };
}
