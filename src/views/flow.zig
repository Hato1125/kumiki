const blueprint = @import("../blueprint.zig");
const Change = blueprint.Change;
const flow_zig = @import("flow.zig");
const geometry = @import("../geometry.zig");
const Constraint = geometry.Constraint;
const Extent = geometry.Extent;
const Point = geometry.Point;
const pass = @import("../layout.zig");
const Box = pass.Box;
const Painter = pass.Painter;
const modifiers = @import("../modifiers.zig");
const Runtime = @import("../runtime.zig").Runtime;
const state = @import("../state.zig");
const tree = @import("../tree.zig");

const Values = struct {
    linger: f32 = 0,
};

fn Held(Contents: type) type {
    const views = @typeInfo(Contents).@"struct".field_types;
    var held: [views.len]type = undefined;
    for (views, 0..) |View, i| held[i] = ?*tree.Region(View);

    return @Tuple(&held);
}

fn none(Contents: type) Held(Contents) {
    var held: Held(Contents) = undefined;
    for (0..held.len) |i| held[i] = null;

    return held;
}

fn Node(View: type) type {
    return struct {
        box: Box = .{},
        values: Values = .{},
        seed: View = undefined,
        shown: ?usize = null,
        leaving: ?f64 = null,
        contents: Held(View.Contents) = none(View.Contents),

        const Self = @This();

        pub fn measure(self: *Self, rt: *Runtime, constraint: Constraint) Extent {
            inline for (0..self.contents.len) |which| {
                if (self.contents[which]) |content|
                    return pass.measure(&content.node, rt, constraint);
            }

            return constraint.constrain(.{});
        }

        pub fn refresh(self: *Self, rt: *Runtime) bool {
            inline for (0..self.contents.len) |which| {
                if (self.contents[which]) |content|
                    return pass.refresh(&content.node, rt);
            }

            return false;
        }

        pub fn paint(self: *Self, painter: *Painter, at: Point) void {
            inline for (0..self.contents.len) |which| {
                if (self.contents[which]) |content|
                    pass.paint(&content.node, painter, at);
            }
        }

        pub fn flex(self: *Self) f32 {
            inline for (0..self.contents.len) |which| {
                if (self.contents[which]) |content|
                    return pass.flexOf(&content.node);
            }

            return 0;
        }

        pub fn absent(self: *Self) bool {
            return self.shown == null;
        }
    };
}

fn Flow(
    Shown: type,
    comptime flow_kind: blueprint.Kind,
    comptime func: anytype,
) type {
    return struct {
        values: flow_zig.Values = .{},
        children: blueprint.None = .{},
        contents: Shown,

        const Self = @This();

        pub const kind = flow_kind;
        pub const Values = flow_zig.Values;
        pub const Bound = blueprint.Unbound(flow_zig.Values);
        pub const effects = .{ .linger = Change.paint };
        pub const Node: type = flow_zig.Node(Self);
        pub const call = func;
        pub const Contents: type = Shown;

        pub fn pick(chosen: state.Returns(func)) ?usize {
            return switch (@typeInfo(@TypeOf(chosen))) {
                .bool => if (flow_kind == .when)
                    (if (chosen) 0 else null)
                else
                    @intFromBool(chosen),
                .@"enum" => @backingInt(chosen),
                .int => @intCast(chosen),
                .optional => if (chosen) |index| @intCast(index) else null,
                else => @compileError(
                    "the function of ui.select returns a bool, an enum, an index or an optional index",
                ),
            };
        }

        pub fn linger(self: Self, seconds: f32) Self {
            if (flow_kind != .when) @compileError("only a ui.when lingers");

            var next = self;
            next.values.linger = seconds;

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

pub fn when(
    comptime condition: anytype,
    content: anytype,
) Flow(blueprint.Children(@TypeOf(.{content})), .when, condition) {
    return .{ .contents = blueprint.children(.{content}) };
}

pub fn select(
    comptime choice: anytype,
    contents: anytype,
) Flow(blueprint.Children(@TypeOf(contents)), .select, choice) {
    return .{ .contents = blueprint.children(contents) };
}
