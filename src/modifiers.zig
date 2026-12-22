const gfx = @import("gfx");
const Corners = gfx.Corners;
const std = @import("std");

const blueprint = @import("blueprint.zig");
const Change = blueprint.Change;
const NodeOf = blueprint.NodeOf;
const Unbound = blueprint.Unbound;
const geometry = @import("geometry.zig");
const Alignment = geometry.Alignment;
const Constraint = geometry.Constraint;
const Extent = geometry.Extent;
const Insets = geometry.Insets;
const Point = geometry.Point;
const input = @import("input.zig");
const pass = @import("layout.zig");
const Box = pass.Box;
const Painter = pass.Painter;
const modifiers = @import("modifiers.zig");
const Runtime = @import("runtime.zig").Runtime;
const shape = @import("views/shape.zig");

fn Base(Self: type) type {
    return switch (@typeInfo(Self)) {
        .pointer => |pointer| pointer.child,
        else => Self,
    };
}

fn base(self: anytype) Base(@TypeOf(self)) {
    return if (@typeInfo(@TypeOf(self)) == .pointer) self.* else self;
}

pub fn Wrapped(Spec: type, Child: type, Marks: type) type {
    return struct {
        values: Spec.Values = .{},
        children: struct { Child },

        pub const kind: blueprint.Kind = .view;
        pub const Values = Spec.Values;
        pub const Bound: type = Marks;
        pub const effects = Spec.effects;
        pub const Node: type = Spec.Node(NodeOf(Child));
        pub const spec = Spec;

        pub fn Rebind(Next: type) type {
            return Wrapped(Spec, Child, Next);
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

fn Plain(Spec: type, Self: type) type {
    return Wrapped(Spec, Base(Self), Unbound(Spec.Values));
}

pub fn Around(
    Spec: type,
    Self: type,
    Given: type,
    comptime name: []const u8,
) type {
    return blueprint.Set(Plain(Spec, Self), Given, name);
}

pub fn around(
    Spec: type,
    self: anytype,
    comptime name: []const u8,
    value: anytype,
) Around(Spec, @TypeOf(self), @TypeOf(.{value}), name) {
    const plain: Plain(Spec, @TypeOf(self)) = .{ .children = .{base(self)} };

    return blueprint.set(plain, name, value);
}

const padding_spec = struct {
    pub const Values = struct { insets: Insets = .{} };
    pub const effects = .{ .insets = Change.measure };

    pub fn Node(Inner: type) type {
        return struct {
            box: Box = .{},
            values: Values = .{},
            children: struct { Inner },

            const Self = @This();

            pub fn measure(
                self: *Self,
                rt: *Runtime,
                constraint: Constraint,
            ) Extent {
                const insets = self.values.insets;
                const horizontal = insets.left + insets.right;
                const vertical = insets.top + insets.bottom;
                const size = pass.measure(
                    &self.children[0],
                    rt,
                    constraint.deflate(horizontal, vertical),
                );

                return constraint.constrain(.{
                    .width = size.width + horizontal,
                    .height = size.height + vertical,
                });
            }

            pub fn layout(self: *Self) void {
                pass.boxOf(&self.children[0]).at = .{
                    .x = self.values.insets.left,
                    .y = self.values.insets.top,
                };
            }
        };
    }
};

pub fn padding(
    self: anytype,
    value: anytype,
) Around(padding_spec, @TypeOf(self), @TypeOf(.{value}), "insets") {
    return around(padding_spec, self, "insets", value);
}

pub const FrameSize = struct {
    width: ?f32 = null,
    height: ?f32 = null,
    min_width: ?f32 = null,
    min_height: ?f32 = null,
    max_width: ?f32 = null,
    max_height: ?f32 = null,
    alignment: Alignment = .center,
};

const frame_spec = struct {
    pub const Values = struct { frame: FrameSize = .{} };
    pub const effects = .{ .frame = Change.measure };

    fn outer(fixed: ?f32, max: ?f32, high: f32, child: f32) f32 {
        if (fixed) |size| return size;

        if (max) |size|
            return if (std.math.isInf(high)) child else @max(child, size);

        return child;
    }

    pub fn Node(Inner: type) type {
        return struct {
            box: Box = .{},
            values: Values = .{},
            children: struct { Inner },

            const Self = @This();

            pub fn measure(
                self: *Self,
                rt: *Runtime,
                constraint: Constraint,
            ) Extent {
                const spec = self.values.frame;
                const width = spec.width orelse spec.max_width orelse geometry.inf;
                const height = spec.height orelse spec.max_height orelse geometry.inf;
                const max: Extent = .{
                    .width = @min(width, constraint.max.width),
                    .height = @min(height, constraint.max.height),
                };
                const size = pass.measure(&self.children[0], rt, .{
                    .min = .{
                        .width = @min(spec.min_width orelse 0, max.width),
                        .height = @min(spec.min_height orelse 0, max.height),
                    },
                    .max = max,
                });

                return constraint.constrain(.{
                    .width = outer(
                        spec.width,
                        spec.max_width,
                        constraint.max.width,
                        size.width,
                    ),
                    .height = outer(
                        spec.height,
                        spec.max_height,
                        constraint.max.height,
                        size.height,
                    ),
                });
            }

            pub fn layout(self: *Self) void {
                const inner = pass.boxOf(&self.children[0]);
                inner.at = self.values.frame.alignment.place(
                    self.box.size,
                    inner.size,
                );
            }
        };
    }
};

pub fn frame(
    self: anytype,
    value: anytype,
) Around(frame_spec, @TypeOf(self), @TypeOf(.{value}), "frame") {
    return around(frame_spec, self, "frame", value);
}

const offset_spec = struct {
    pub const Values = struct { offset: Point = .{} };
    pub const effects = .{ .offset = Change.place };

    pub fn Node(Inner: type) type {
        return struct {
            box: Box = .{},
            values: Values = .{},
            children: struct { Inner },

            const Self = @This();

            pub const overflows = true;

            pub fn measure(
                self: *Self,
                rt: *Runtime,
                constraint: Constraint,
            ) Extent {
                return pass.measure(&self.children[0], rt, constraint);
            }

            pub fn layout(self: *Self) void {
                pass.boxOf(&self.children[0]).at = self.values.offset;
            }

            pub fn assign(
                self: *Self,
                _: *Runtime,
                comptime _: []const u8,
                next: Point,
            ) void {
                self.values.offset = next;
                self.layout();
            }
        };
    }
};

pub fn offset(
    self: anytype,
    value: anytype,
) Around(offset_spec, @TypeOf(self), @TypeOf(.{value}), "offset") {
    return around(offset_spec, self, "offset", value);
}

const flex_spec = struct {
    pub const Values = struct { flex: f32 = 1 };
    pub const effects = .{ .flex = Change.parent };

    pub fn Node(Inner: type) type {
        return struct {
            values: Values = .{},
            children: struct { Inner },

            pub const transparent = true;

            pub fn flex(self: *const @This()) f32 {
                return self.values.flex;
            }
        };
    }
};

pub fn flex(
    self: anytype,
    value: anytype,
) Around(flex_spec, @TypeOf(self), @TypeOf(.{value}), "flex") {
    return around(flex_spec, self, "flex", value);
}

const clip_spec = struct {
    pub const Values = struct { corners: Corners = .{} };
    pub const effects = .{ .corners = Change.paint };

    pub fn Node(Inner: type) type {
        return struct {
            box: Box = .{},
            values: Values = .{},
            children: struct { Inner },

            const Self = @This();

            pub const clips = true;

            pub fn measure(
                self: *Self,
                rt: *Runtime,
                constraint: Constraint,
            ) Extent {
                return pass.measure(&self.children[0], rt, constraint);
            }

            pub fn paint(self: *Self, painter: *Painter, at: Point) void {
                painter.canvas.push(.{
                    .clip = .{
                        .x = at.x,
                        .y = at.y,
                        .width = self.box.size.width,
                        .height = self.box.size.height,
                    },
                    .corners = self.values.corners,
                });
                pass.paintInside(self, painter, at);
                painter.canvas.pop();
            }
        };
    }
};

pub fn clip(
    self: anytype,
    value: anytype,
) Around(clip_spec, @TypeOf(self), @TypeOf(.{value}), "corners") {
    return around(clip_spec, self, "corners", value);
}

const cover_spec = struct {
    pub const Values = struct { cover: bool = true };
    pub const effects = .{ .cover = Change.place };

    pub fn Node(Inner: type) type {
        return struct {
            values: Values = .{},
            children: struct { Inner },

            pub const covers = true;
            pub const transparent = true;
        };
    }
};

pub fn cover(
    self: anytype,
    value: anytype,
) Around(cover_spec, @TypeOf(self), @TypeOf(.{value}), "cover") {
    return around(cover_spec, self, "cover", value);
}

const opacity_spec = struct {
    pub const Values = struct { opacity: f32 = 1 };
    pub const effects = .{ .opacity = Change.paint };

    pub fn Node(Inner: type) type {
        return struct {
            box: Box = .{},
            values: Values = .{},
            children: struct { Inner },

            pub const hollow = true;

            const Self = @This();

            pub fn measure(
                self: *Self,
                rt: *Runtime,
                constraint: Constraint,
            ) Extent {
                return pass.measure(&self.children[0], rt, constraint);
            }

            pub fn paint(self: *Self, painter: *Painter, at: Point) void {
                const value = std.math.clamp(self.values.opacity, 0, 1);
                if (value == 0) return;
                if (value == 1) return pass.paintInside(self, painter, at);

                painter.canvas.push(.{ .opacity = value });
                pass.paintInside(self, painter, at);
                painter.canvas.pop();
            }
        };
    }
};

pub fn opacity(
    self: anytype,
    value: anytype,
) Around(opacity_spec, @TypeOf(self), @TypeOf(.{value}), "opacity") {
    return around(opacity_spec, self, "opacity", value);
}

pub const Scale = struct {
    by: f32 = 1,
    inset: f32 = 0,

    pub fn of(value: f32) Scale {
        return .{ .by = value };
    }

    fn factorFor(self: Scale, size: Extent) f32 {
        const longest = @max(size.width, size.height);
        if (longest <= 0) return self.by;

        return self.by * @max(0, 1 - 2 * self.inset / longest);
    }
};

const scale_spec = struct {
    pub const Values = struct { scale: Scale = .{} };
    pub const effects = .{ .scale = Change.paint };

    pub fn Node(Inner: type) type {
        return struct {
            box: Box = .{},
            values: Values = .{},
            children: struct { Inner },

            pub const hollow = true;

            const Self = @This();

            pub fn measure(
                self: *Self,
                rt: *Runtime,
                constraint: Constraint,
            ) Extent {
                return pass.measure(&self.children[0], rt, constraint);
            }

            pub fn paint(self: *Self, painter: *Painter, at: Point) void {
                const size = self.box.size;
                const factor = self.values.scale.factorFor(size);
                if (factor == 1) return pass.paintInside(self, painter, at);

                painter.canvas.push(.{
                    .scale = factor,
                    .origin = .{
                        .x = at.x + size.width / 2,
                        .y = at.y + size.height / 2,
                    },
                });
                pass.paintInside(self, painter, at);
                painter.canvas.pop();
            }
        };
    }
};

pub fn scale(
    self: anytype,
    value: anytype,
) Around(scale_spec, @TypeOf(self), @TypeOf(.{value}), "scale") {
    return around(scale_spec, self, "scale", value);
}

const backing_spec = struct {
    pub const Values: type = struct {};
    pub const effects = .{};

    pub fn Node(Inner: type) type {
        _ = Inner;
        unreachable;
    }
};

fn BackedNode(Behind: type, Front: type) type {
    return struct {
        box: Box = .{},
        values: backing_spec.Values = .{},
        children: struct {
            Behind,
            Front,
        },

        const Self = @This();

        pub fn measure(self: *Self, rt: *Runtime, constraint: Constraint) Extent {
            const size = pass.measure(&self.children[1], rt, constraint);
            _ = pass.measure(&self.children[0], rt, .tight(size));

            return size;
        }
    };
}

pub fn Backed(Behind: type, Front: type) type {
    return struct {
        values: backing_spec.Values = .{},
        children: struct {
            Behind,
            Front,
        },

        pub const kind: blueprint.Kind = .view;
        pub const Values = backing_spec.Values;
        pub const Bound = Unbound(backing_spec.Values);
        pub const effects = backing_spec.effects;
        pub const Node = BackedNode(NodeOf(Behind), NodeOf(Front));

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

fn isView(Given: type) bool {
    return @typeInfo(Given) == .@"struct" and (@hasDecl(Given, "kind") or @hasDecl(Given, "view"));
}

fn Back(Given: type) type {
    const Value = blueprint.FieldAt(Given, 0);
    if (isView(Value)) return Value;

    return blueprint.Set(shape.Shape(Unbound(shape.Values)), Given, "fill");
}

pub fn bg(
    self: anytype,
    back: anytype,
) Backed(Back(@TypeOf(.{back})), Base(@TypeOf(self))) {
    const behind = if (comptime isView(@TypeOf(back)))
        back
    else
        shape.shape(.rectangle).fill(back);

    return .{ .children = .{
        behind,
        base(self),
    } };
}

pub fn apply(
    self: anytype,
    comptime change: anytype,
) @TypeOf(change(base(self))) {
    return change(base(self));
}

fn Handling(comptime handler_kind: input.HandlerKind, comptime func: anytype) type {
    return struct {
        pub const Values: type = struct {};
        pub const effects = .{};
        pub const handles = handler_kind;
        pub const handler = func;
        pub const Event = input.EventOf(handler_kind);

        pub fn Node(Inner: type) type {
            return if (handler_kind == .size) Sized(Inner) else blueprint.Through(Inner);
        }
    };
}

fn Sized(Inner: type) type {
    return struct {
        told: ?Extent = null,
        children: struct { Inner },

        pub const transparent = true;
    };
}

fn Handled(
    Self: type,
    comptime handler_kind: input.HandlerKind,
    comptime func: anytype,
) type {
    return Plain(Handling(handler_kind, func), Self);
}

pub fn onTap(
    self: anytype,
    comptime func: anytype,
) Handled(@TypeOf(self), .tap, func) {
    return .{ .children = .{base(self)} };
}

pub fn onKey(
    self: anytype,
    comptime func: anytype,
) Handled(@TypeOf(self), .key, func) {
    return .{ .children = .{base(self)} };
}

pub fn onInput(
    self: anytype,
    comptime func: anytype,
) Handled(@TypeOf(self), .input, func) {
    return .{ .children = .{base(self)} };
}

pub fn onWheel(
    self: anytype,
    comptime func: anytype,
) Handled(@TypeOf(self), .wheel, func) {
    return .{ .children = .{base(self)} };
}

pub fn onPointer(
    self: anytype,
    comptime func: anytype,
) Handled(@TypeOf(self), .pointer, func) {
    return .{ .children = .{base(self)} };
}

pub fn onHover(
    self: anytype,
    comptime func: anytype,
) Handled(@TypeOf(self), .hover, func) {
    return .{ .children = .{base(self)} };
}

pub fn onSize(
    self: anytype,
    comptime func: anytype,
) Handled(@TypeOf(self), .size, func) {
    return .{ .children = .{base(self)} };
}

pub fn onDrop(
    self: anytype,
    comptime func: anytype,
) Handled(@TypeOf(self), .drop, func) {
    return .{ .children = .{base(self)} };
}

fn Bound(comptime chord: input.Chord, comptime func: anytype) type {
    return struct {
        pub const Values: type = struct {};
        pub const effects = .{};
        pub const handles: input.HandlerKind = .shortcut;
        pub const handler = func;
        pub const Event = void;
        pub const keys = chord;

        pub fn Node(Inner: type) type {
            return blueprint.Through(Inner);
        }
    };
}

pub fn onShortcut(
    self: anytype,
    comptime keys: anytype,
    comptime func: anytype,
) Plain(Bound(input.Chord.of(keys), func), @TypeOf(self)) {
    return .{ .children = .{base(self)} };
}
