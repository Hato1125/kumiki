const gfx = @import("gfx");
const Border = gfx.Border;
const Color = gfx.Color;
const Corners = gfx.Corners;

const blueprint = @import("../blueprint.zig");
const Change = blueprint.Change;
const Set = blueprint.Set;
const geometry = @import("../geometry.zig");
const Constraint = geometry.Constraint;
const Extent = geometry.Extent;
const Point = geometry.Point;
const pass = @import("../layout.zig");
const Box = pass.Box;
const Painter = pass.Painter;
const modifiers = @import("../modifiers.zig");
const Runtime = @import("../runtime.zig").Runtime;
const shape_zig = @import("shape.zig");

pub const Outline = enum {
    circle,
    rectangle,
};

pub const Values = struct {
    outline: Outline = .rectangle,
    fill: Color = .black,
    stroke: Border = .{},
    radius: Corners = .{},
};

pub const Node = struct {
    box: Box = .{},
    values: Values = .{},
    children: blueprint.None = .{},

    pub fn measure(_: *Node, _: *Runtime, constraint: Constraint) Extent {
        return constraint.biggest();
    }

    pub fn paint(self: *Node, painter: *Painter, at: Point) void {
        const size = self.box.size;
        const values = self.values;
        if (values.fill.a == 0 and !(values.stroke.width > 0 and values.stroke.color.a > 0))
            return;

        switch (values.outline) {
            .circle => painter.canvas.circle(.{
                .x = at.x + size.width / 2,
                .y = at.y + size.height / 2,
                .radius = @min(size.width, size.height) / 2,
                .color = values.fill,
                .border = values.stroke,
            }),
            .rectangle => painter.canvas.rect(.{
                .x = at.x,
                .y = at.y,
                .width = size.width,
                .height = size.height,
                .color = values.fill,
                .corners = values.radius,
                .border = values.stroke,
            }),
        }
    }
};

pub fn Shape(Marks: type) type {
    return struct {
        values: shape_zig.Values = .{},
        children: blueprint.None = .{},

        const Self = @This();

        pub const kind: blueprint.Kind = .view;
        pub const Values = shape_zig.Values;
        pub const Bound: type = Marks;
        pub const effects = .{
            .outline = Change.paint,
            .fill = Change.paint,
            .stroke = Change.paint,
            .radius = Change.paint,
        };
        pub const Node = shape_zig.Node;

        pub fn Rebind(Next: type) type {
            return Shape(Next);
        }

        pub fn fill(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "fill") {
            return blueprint.set(self, "fill", value);
        }

        pub fn stroke(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "stroke") {
            return blueprint.set(self, "stroke", value);
        }

        pub fn radius(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "radius") {
            return blueprint.set(self, "radius", value);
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

pub fn shape(outline: Outline) Shape(blueprint.Unbound(Values)) {
    return .{ .values = .{ .outline = outline } };
}
