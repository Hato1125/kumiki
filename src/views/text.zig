const gfx = @import("gfx");
const Color = gfx.Color;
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
const modifiers = @import("../modifiers.zig");
const Runtime = @import("../runtime.zig").Runtime;
const text_zig = @import("text.zig");

pub const max_fallbacks = 4;

pub const Weight = struct {
    value: f32,

    pub const thin: Weight = .{ .value = 100 };
    pub const light: Weight = .{ .value = 300 };
    pub const regular: Weight = .{ .value = 400 };
    pub const medium: Weight = .{ .value = 500 };
    pub const semibold: Weight = .{ .value = 600 };
    pub const bold: Weight = .{ .value = 700 };
    pub const black: Weight = .{ .value = 900 };

    pub fn of(value: f32) Weight {
        return .{ .value = value };
    }
};

pub const Values = struct {
    content: []const u8 = "",
    size: f32 = 16,
    weight: Weight = .regular,
    font: ?[]const u8 = null,
    fallback: [max_fallbacks]?[]const u8 = @splat(null),
    color: Color = .black,
    line_height: ?f32 = null,
    letter_spacing: f32 = 0,
    wrap: bool = true,
    alignment: gfx.TextAlign = .start,
};

pub const Node = struct {
    box: Box = .{},
    values: Values = .{},
    children: blueprint.None = .{},
    // The text of a function may live only until the function runs again,
    // so the node keeps its own copy.
    owned: std.ArrayList(u8) = .empty,
    natural: ?*gfx.TextLayout = null,
    wrapped: ?*gfx.TextLayout = null,
    wrapped_width: f32 = 0,
    generation: u32 = 0,
    stale: bool = true,

    pub fn assign(
        self: *Node,
        rt: *Runtime,
        comptime name: []const u8,
        next: @FieldType(Values, name),
    ) void {
        if (comptime std.mem.eql(u8, name, "content")) {
            self.owned.clearRetainingCapacity();
            self.owned.appendSlice(rt.allocator, next) catch {
                // The text stays empty when there is no memory for it.
            };
            self.values.content = self.owned.items;
        } else {
            @field(self.values, name) = next;
        }

        if (comptime !std.mem.eql(u8, name, "color")) self.stale = true;
    }

    fn release(self: *Node, rt: *Runtime) void {
        const texts = rt.texts orelse return;

        if (self.natural) |laid| texts.destroy(laid);
        if (self.wrapped) |laid| texts.destroy(laid);
        self.natural = null;
        self.wrapped = null;
    }

    fn build(self: *Node, rt: *Runtime, width: ?f32) ?*gfx.TextLayout {
        const texts = rt.texts orelse return null;
        const values = self.values;
        var fonts: [1 + max_fallbacks]gfx.Font = undefined;
        var count: usize = 0;

        if (rt.font(values.font)) |font| {
            fonts[count] = font;
            count += 1;
        }
        for (values.fallback) |fallback| {
            const name = fallback orelse continue;
            const font = rt.fontNamed(name) orelse continue;
            fonts[count] = font;
            count += 1;
        }

        return texts.create(values.content, .{
            .fonts = fonts[0..count],
            .size = values.size,
            .weight = values.weight.value,
            .line_height = values.line_height,
            .tracking = values.letter_spacing,
            .width = width,
            .alignment = values.alignment,
        }, rt.scale) catch null;
    }

    pub fn measure(self: *Node, rt: *Runtime, constraint: Constraint) Extent {
        if (self.stale or self.generation != rt.generation) {
            self.release(rt);
            self.stale = false;
            self.generation = rt.generation;
        }

        if (self.natural == null) self.natural = self.build(rt, null);
        const natural = self.natural orelse return constraint.constrain(.{});
        const max = constraint.max.width;

        if (!self.values.wrap or std.math.isInf(max) or natural.width <= max) {
            if (self.wrapped) |laid| rt.texts.?.destroy(laid);
            self.wrapped = null;

            return constraint.constrain(.{
                .width = natural.width,
                .height = natural.height,
            });
        }

        if (self.wrapped == null or self.wrapped_width != max) {
            if (self.wrapped) |laid| rt.texts.?.destroy(laid);
            self.wrapped = self.build(rt, max);
            self.wrapped_width = max;
        }
        const wrapped = self.wrapped orelse return constraint.constrain(.{});

        return constraint.constrain(.{
            .width = if (self.values.alignment == .start) @min(wrapped.width, max) else max,
            .height = wrapped.height,
        });
    }

    pub fn paint(self: *Node, painter: *Painter, at: Point) void {
        if (self.values.color.a == 0) return;

        const laid = self.wrapped orelse self.natural orelse return;
        painter.canvas.text(.{
            .x = at.x,
            .y = at.y,
            .layout = laid,
            .color = self.values.color,
        });
    }

    pub fn deinit(self: *Node, rt: *Runtime) void {
        self.release(rt);
        self.owned.deinit(rt.allocator);
    }
};

pub fn Text(Marks: type) type {
    return struct {
        values: text_zig.Values = .{},
        children: blueprint.None = .{},

        const Self = @This();

        pub const kind: blueprint.Kind = .view;
        pub const Values = text_zig.Values;
        pub const Bound: type = Marks;
        pub const effects = .{
            .content = Change.measure,
            .size = Change.measure,
            .weight = Change.measure,
            .font = Change.measure,
            .fallback = Change.measure,
            .color = Change.paint,
            .line_height = Change.measure,
            .letter_spacing = Change.measure,
            .wrap = Change.measure,
            .alignment = Change.measure,
        };
        pub const Node = text_zig.Node;

        pub fn Rebind(Next: type) type {
            return Text(Next);
        }

        pub fn size(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "size") {
            return blueprint.set(self, "size", value);
        }

        pub fn weight(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "weight") {
            return blueprint.set(self, "weight", value);
        }

        pub fn font(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "font") {
            return blueprint.set(self, "font", value);
        }

        pub fn fallback(self: Self, name: []const u8) Self {
            var next = self;
            for (&next.values.fallback) |*slot| {
                if (slot.* != null) continue;

                slot.* = name;
                break;
            }

            return next;
        }

        pub fn color(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "color") {
            return blueprint.set(self, "color", value);
        }

        pub fn lineHeight(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "line_height") {
            return blueprint.set(self, "line_height", value);
        }

        pub fn letterSpacing(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "letter_spacing") {
            return blueprint.set(self, "letter_spacing", value);
        }

        pub fn wrap(
            self: Self,
            value: anytype,
        ) Set(Self, @TypeOf(.{value}), "wrap") {
            return blueprint.set(self, "wrap", value);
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

pub const Plain = Text(blueprint.Unbound(Values));

pub fn text(content: anytype) Set(Plain, @TypeOf(.{content}), "content") {
    return blueprint.set(Plain{}, "content", content);
}
