const std = @import("std");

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
const list_zig = @import("list.zig");
const modifiers = @import("../modifiers.zig");
const Runtime = @import("../runtime.zig").Runtime;
const state = @import("../state.zig");
const tree = @import("../tree.zig");

pub const Values = struct {
    gap: f32 = 0,
    tile: ?f32 = null,
};

const Grid = struct {
    columns: usize = 1,
    width: f32,

    fn of(values: Values, width: f32) Grid {
        const tile = values.tile orelse return .{ .width = width };
        if (std.math.isInf(width)) return .{ .width = width };

        const columns = @max(1, @floor((width + values.gap) / (tile + values.gap)));

        return .{
            .columns = @trunc(columns),
            .width = (width - values.gap * (columns - 1)) / columns,
        };
    }
};

fn ElementOf(comptime source: anytype) type {
    const Slice = state.Returns(source);
    const info = @typeInfo(Slice);
    if (info != .pointer or info.pointer.size != .slice)
        @compileError("the source of ui.list returns a slice");

    return info.pointer.child;
}

fn Taken(Element: type, comptime func: anytype) type {
    for (state.Params(func)) |Param|
        if (Param == Element or Param == *const Element) return Param.?;

    return void;
}

pub fn Row(Element: type, comptime make: anytype) type {
    return struct {
        values: struct {} = .{},
        children: blueprint.None = .{},

        pub const kind: blueprint.Kind = .dynamic;
        pub const call = make;
        pub const Content = state.Returns(make);
        pub const Extra = Taken(Element, make);
        pub const Item: type = Element;
    };
}

fn KeyOf(comptime key_fn: anytype) type {
    if (@TypeOf(key_fn) == void) return usize;

    return state.Returns(key_fn);
}

pub fn Held(View: type) type {
    return struct {
        region: *tree.Region(View.Shown),
        key: View.Key,
        kept: bool = false,
    };
}

fn Node(View: type) type {
    return struct {
        box: Box = .{},
        values: Values = .{},
        seed: View = undefined,
        // A row stays where it is in memory: a new order moves only these.
        rows: std.ArrayList(Held(View)) = .empty,

        const Self = @This();

        pub fn measure(self: *Self, rt: *Runtime, constraint: Constraint) Extent {
            const grid: Grid = .of(self.values, constraint.max.width);
            const tiled = self.values.tile != null and !std.math.isInf(grid.width);
            var size: Extent = .{};
            var line: f32 = 0;

            for (self.rows.items, 0..) |row, index| {
                const row_size = pass.measure(&row.region.node, rt, .{
                    .min = .{ .width = if (tiled) grid.width else 0 },
                    .max = .{
                        .width = grid.width,
                        .height = geometry.inf,
                    },
                });
                size.width = @max(size.width, row_size.width);

                if (index % grid.columns == 0) {
                    if (index > 0) size.height += line + self.values.gap;
                    line = 0;
                }
                line = @max(line, row_size.height);
            }
            size.height += line;

            if (!std.math.isInf(constraint.max.width))
                size.width = constraint.max.width;

            return constraint.constrain(size);
        }

        pub fn layout(self: *Self) void {
            const grid: Grid = .of(self.values, self.box.constraint.max.width);
            var y: f32 = 0;
            var line: f32 = 0;

            for (self.rows.items, 0..) |row, index| {
                const column = index % grid.columns;
                if (column == 0 and index > 0) {
                    y += line + self.values.gap;
                    line = 0;
                }

                const box = pass.boxOf(&row.region.node);
                box.at = .{
                    .x = if (column == 0) 0 else @as(f32, @floatFromInt(column)) * (grid.width + self.values.gap),
                    .y = y,
                };
                line = @max(line, box.size.height);
            }
        }

        pub fn refresh(self: *Self, rt: *Runtime) bool {
            var resized = false;
            for (self.rows.items) |row|
                resized = pass.refresh(&row.region.node, rt) or resized;

            return resized;
        }

        pub fn paint(self: *Self, painter: *Painter, at: Point) void {
            for (self.rows.items) |row|
                pass.paint(&row.region.node, painter, at);
        }

        pub fn absent(self: *Self) bool {
            return self.rows.items.len == 0;
        }
    };
}

pub fn List(
    Marks: type,
    comptime source: anytype,
    comptime make: anytype,
    comptime key_fn: anytype,
) type {
    return struct {
        values: list_zig.Values = .{},
        children: blueprint.None = .{},

        const Self = @This();

        pub const kind: blueprint.Kind = .list;
        pub const Values = list_zig.Values;
        pub const Bound: type = Marks;
        pub const effects = .{
            .gap = Change.measure,
            .tile = Change.measure,
        };
        pub const Node: type = list_zig.Node(Self);
        pub const call = source;
        pub const Element = ElementOf(source);
        pub const Shown = Row(Element, make);
        pub const Contents = struct { Shown };
        pub const Key = KeyOf(key_fn);

        pub fn Rebind(Next: type) type {
            return List(Next, source, make, key_fn);
        }

        pub fn keyOf(element: *const Element, index: usize) Key {
            if (@TypeOf(key_fn) == void) return index;

            return key_fn(if (comptime state.Params(key_fn)[0].? == Element) element.* else element);
        }

        pub fn key(
            self: Self,
            comptime func: anytype,
        ) List(Marks, source, make, func) {
            return .{ .values = self.values };
        }

        pub fn gap(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "gap") {
            return blueprint.set(self, "gap", value);
        }

        pub fn tile(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "tile") {
            return blueprint.set(self, "tile", value);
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

pub fn list(
    comptime source: anytype,
    comptime make: anytype,
) List(blueprint.Unbound(Values), source, make, {}) {
    return .{};
}
