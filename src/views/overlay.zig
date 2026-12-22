const blueprint = @import("../blueprint.zig");
const NodeOf = blueprint.NodeOf;
const geometry = @import("../geometry.zig");
const Alignment = geometry.Alignment;
const Constraint = geometry.Constraint;
const Extent = geometry.Extent;
const Point = geometry.Point;
const pass = @import("../layout.zig");
const Box = pass.Box;
const Painter = pass.Painter;
const modifiers = @import("../modifiers.zig");
const overlay_zig = @import("overlay.zig");
const Runtime = @import("../runtime.zig").Runtime;

pub const Placement = union(enum) {
    anchored: Alignment,
    fixed: Point,

    pub const top_left: Placement = .{ .anchored = .top_left };
    pub const top: Placement = .{ .anchored = .top };
    pub const top_right: Placement = .{ .anchored = .top_right };
    pub const left: Placement = .{ .anchored = .left };
    pub const center: Placement = .{ .anchored = .center };
    pub const right: Placement = .{ .anchored = .right };
    pub const bottom_left: Placement = .{ .anchored = .bottom_left };
    pub const bottom: Placement = .{ .anchored = .bottom };
    pub const bottom_right: Placement = .{ .anchored = .bottom_right };

    pub fn at(x: f32, y: f32) Placement {
        return .{ .fixed = .{
            .x = x,
            .y = y,
        } };
    }
};

pub const Values = struct {
    placement: Placement = .bottom_left,
    attach: Alignment = .top_left,
};

fn Node(Inner: type) type {
    return struct {
        box: Box = .{},
        values: Values = .{},
        children: struct { Inner },
        shown_at: Point = .{},

        const Self = @This();

        pub const floats = true;

        pub fn measure(self: *Self, rt: *Runtime, constraint: Constraint) Extent {
            _ = pass.measure(&self.children[0], rt, .{ .max = rt.window });

            return constraint.constrain(.{});
        }

        pub fn layout(self: *Self) void {
            pass.boxOf(&self.children[0]).at = .{};
        }

        pub fn absent(_: *Self) bool {
            return true;
        }

        pub fn paint(self: *Self, painter: *Painter, _: Point) void {
            const size = pass.boxOf(&self.children[0]).size;
            const window = painter.rt.window;
            const anchor = painter.previous;
            const target: Point = switch (self.values.placement) {
                .anchored => |point| .{
                    .x = anchor.x + anchor.width * point.x,
                    .y = anchor.y + anchor.height * point.y,
                },
                .fixed => |point| point,
            };
            const attach = self.values.attach;

            self.shown_at = .{
                .x = within(target.x - size.width * attach.x, window.width - size.width),
                .y = within(target.y - size.height * attach.y, window.height - size.height),
            };
            painter.later(.{
                .node = self,
                .at = self.shown_at,
                .draw = draw,
            });
        }

        fn within(value: f32, max: f32) f32 {
            return @max(0, @min(value, max));
        }

        fn draw(raw: *anyopaque, painter: *Painter, at: Point) void {
            const self: *Self = @ptrCast(@alignCast(raw));
            pass.paint(&self.children[0], painter, at);
        }
    };
}

pub fn Overlay(Marks: type, Child: type) type {
    return struct {
        values: overlay_zig.Values = .{},
        children: struct { Child },

        const Self = @This();

        pub const kind: blueprint.Kind = .view;
        pub const Values = overlay_zig.Values;
        pub const Bound: type = Marks;
        pub const effects = .{
            .placement = blueprint.Change.paint,
            .attach = blueprint.Change.paint,
        };
        pub const Node: type = overlay_zig.Node(NodeOf(Child));

        pub fn Rebind(Next: type) type {
            return Overlay(Next, Child);
        }

        pub fn place(
            self: Self,
            value: anytype,
        ) blueprint.Set(Self, @TypeOf(.{value}), "placement") {
            return blueprint.set(self, "placement", value);
        }

        pub fn attach(self: Self, point: Alignment) Self {
            var next = self;
            next.values.attach = point;

            return next;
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

pub fn overlay(
    placement: Placement,
    content: anytype,
) Overlay(blueprint.Unbound(Values), @FieldType(blueprint.Children(@TypeOf(.{content})), "0")) {
    return .{
        .values = .{ .placement = placement },
        .children = blueprint.children(.{content}),
    };
}
