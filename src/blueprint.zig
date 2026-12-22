const std = @import("std");

const Box = @import("layout.zig").Box;
const motion = @import("motion.zig");
const Motion = motion.Motion;

pub const Change = enum {
    measure,
    paint,
    parent,
    place,
};

pub const Kind = enum {
    component,
    dynamic,
    list,
    select,
    view,
    when,
};

pub const None = @Tuple(&.{});

pub fn FieldAt(Tuple: type, index: usize) type {
    return @typeInfo(Tuple).@"struct".field_types[index];
}

pub fn kindOf(View: type) Kind {
    if (@typeInfo(View) != .@"struct")
        @compileError(@typeName(View) ++ " is not a view");
    if (@hasDecl(View, "kind")) return View.kind;
    if (@hasDecl(View, "view")) return .component;

    @compileError(@typeName(View) ++ " is neither a view nor a component");
}

pub fn Source(comptime func: anytype) type {
    return struct {
        pub const call = func;
    };
}

fn Fixed(comptime how: Motion) type {
    return struct {
        pub const fixed = how;
    };
}

pub fn Animated(Inner: type, How: type) type {
    return struct {
        pub const Value: type = Inner;
        pub const Pace: type = How;
    };
}

fn Animate(Given: type, How: type) type {
    const Inner = Marker(Given);

    return struct {
        value: if (Inner == void) FieldAt(Given, 0) else None,

        pub const animate = Animated(Inner, How);
    };
}

fn Pace(comptime how: anytype) type {
    if (@typeInfo(@TypeOf(how)) == .@"fn") return Source(how);

    return Fixed(how);
}

pub fn animate(
    value: anytype,
    comptime how: anytype,
) Animate(@TypeOf(.{value}), Pace(how)) {
    const Inner = Marker(@TypeOf(.{value}));

    return .{ .value = if (Inner == void) value else .{} };
}

// `Given` is the type of `.{value}`: a function in a tuple literal becomes a
// comptime field, which keeps the function itself in the type.
pub fn Marker(Given: type) type {
    const info = @typeInfo(Given).@"struct";
    const Value = FieldAt(Given, 0);

    if (@typeInfo(Value) == .@"fn")
        return Source(info.field_attrs[0].defaultValue(Value).?);
    if (@typeInfo(Value) == .@"struct" and @hasDecl(Value, "animate"))
        return Value.animate;

    return void;
}

pub fn isMoving(Mark: type) bool {
    return Mark != void and @hasDecl(Mark, "Pace");
}

pub fn SourceOf(Mark: type) ?type {
    if (Mark == void) return null;
    if (@hasDecl(Mark, "call")) return Mark;
    if (Mark.Value == void) return null;

    return Mark.Value;
}

pub fn coerce(T: type, value: anytype) T {
    @setEvalBranchQuota(1_000_000);

    const Given = @TypeOf(value);
    if (Given == T) return value;

    const numeric = switch (@typeInfo(Given)) {
        .comptime_float, .comptime_int, .float, .int => true,
        else => false,
    };
    if (numeric and @typeInfo(T) == .@"struct") {
        if (@hasDecl(T, "of")) return T.of(value);
        if (@hasDecl(T, "all")) return T.all(value);
    }

    // A name such as `.bold` that went through `anytype` no longer finds
    // the declaration it stands for.
    if (@typeInfo(Given) == .enum_literal and @typeInfo(T) == .@"struct")
        return @field(T, @tagName(value));

    if (@typeInfo(Given) == .@"struct" and @typeInfo(T) == .@"struct")
        return fromLiteral(T, value);

    return value;
}

fn fromLiteral(T: type, value: anytype) T {
    const Given = @TypeOf(value);
    const wanted = @typeInfo(T).@"struct";
    var result: T = undefined;

    inline for (@typeInfo(Given).@"struct".field_names) |name| {
        if (!@hasField(T, name))
            @compileError(@typeName(T) ++ " has no field named " ++ name);
    }

    inline for (
        wanted.field_names,
        wanted.field_types,
        wanted.field_attrs,
    ) |name, Wanted, attrs| {
        if (@hasField(Given, name))
            @field(result, name) = coerce(Wanted, @field(value, name))
        else if (attrs.defaultValue(Wanted)) |default|
            @field(result, name) = default
        else
            @compileError("the " ++ name ++ " of " ++ @typeName(T) ++ " is missing");
    }

    return result;
}

pub fn indexOf(Values: type, comptime name: []const u8) usize {
    for (@typeInfo(Values).@"struct".field_names, 0..) |field, i|
        if (std.mem.eql(u8, field, name)) return i;

    @compileError(@typeName(Values) ++ " has no value named " ++ name);
}

pub fn Unbound(Values: type) type {
    const len = @typeInfo(Values).@"struct".field_names.len;
    const marks: [len]type = @splat(void);

    return @Tuple(&marks);
}

fn Rebound(
    Bound: type,
    Mark: type,
    comptime index: usize,
) type {
    var marks = @typeInfo(Bound).@"struct".field_types[0..].*;
    marks[index] = Mark;

    return @Tuple(&marks);
}

pub fn Set(
    View: type,
    Given: type,
    comptime name: []const u8,
) type {
    @setEvalBranchQuota(1_000_000);

    const index = indexOf(View.Values, name);

    return View.Rebind(Rebound(View.Bound, Marker(Given), index));
}

pub fn set(
    view: anytype,
    comptime name: []const u8,
    value: anytype,
) Set(@TypeOf(view), @TypeOf(.{value}), name) {
    @setEvalBranchQuota(1_000_000);

    const View = @TypeOf(view);
    const Mark = Marker(@TypeOf(.{value}));
    const Value = @FieldType(View.Values, name);
    var next: Set(View, @TypeOf(.{value}), name) = .{
        .values = view.values,
        .children = view.children,
    };

    if (Mark == void) {
        @field(next.values, name) = coerce(Value, value);
    } else if (SourceOf(Mark) == null) {
        @field(next.values, name) = coerce(Value, value.value);
    } else {
        // The value comes from a function, so the default stays until the
        // function has run.
    }

    return next;
}

pub fn Dynamic(comptime func: anytype) type {
    const Returns: type = @typeInfo(@TypeOf(func)).@"fn".return_type orelse @compileError(
        "a view function must name the view it returns",
    );

    return struct {
        values: struct {} = .{},
        children: None = .{},

        pub const kind: Kind = .dynamic;
        pub const call = func;
        pub const Content: type = Returns;
        pub const Extra = void;
    };
}

fn Child(Given: type, comptime index: usize) type {
    const info = @typeInfo(Given).@"struct";
    const Value = FieldAt(Given, index);

    if (@typeInfo(Value) == .@"fn")
        return Dynamic(info.field_attrs[index].defaultValue(Value).?);

    _ = kindOf(Value);

    return Value;
}

pub fn Children(Given: type) type {
    @setEvalBranchQuota(1_000_000);

    const info = @typeInfo(Given);
    if (info != .@"struct" or !info.@"struct".is_tuple)
        @compileError("children are given as a tuple: .{ first, second }");

    var views: [info.@"struct".field_types.len]type = undefined;
    for (0..views.len) |i| views[i] = Child(Given, i);

    return @Tuple(&views);
}

pub fn children(given: anytype) Children(@TypeOf(given)) {
    @setEvalBranchQuota(1_000_000);

    const Given = @TypeOf(given);
    var views: Children(Given) = undefined;

    inline for (0..@typeInfo(Given).@"struct".field_types.len) |i| {
        views[i] = if (comptime @typeInfo(FieldAt(Given, i)) == .@"fn") .{} else given[i];
    }

    return views;
}

pub fn ChildViews(View: type) []const type {
    return switch (comptime kindOf(View)) {
        .component => &.{@TypeOf(View.view)},
        .dynamic => &.{View.Content},
        .list, .select, .when => &.{},
        .view => @typeInfo(@FieldType(View, "children")).@"struct".field_types,
    };
}

pub fn ViewAt(View: type, comptime path: []const usize) type {
    @setEvalBranchQuota(1_000_000);

    if (path.len == 0) return View;

    return ViewAt(ChildViews(View)[path[0]], path[1..]);
}

pub fn NodeOf(View: type) type {
    return switch (comptime kindOf(View)) {
        .component => ComponentNode(View),
        .dynamic => DynamicNode(NodeOf(View.Content)),
        .list, .select, .view, .when => View.Node,
    };
}

pub fn Nodes(Views: type) type {
    @setEvalBranchQuota(1_000_000);

    const views = @typeInfo(Views).@"struct".field_types;
    var nodes: [views.len]type = undefined;
    for (views, 0..) |View, i| nodes[i] = NodeOf(View);

    return @Tuple(&nodes);
}

pub fn Through(Inner: type) type {
    return struct {
        children: struct { Inner },

        pub const transparent = true;
    };
}

pub fn DynamicNode(Inner: type) type {
    return struct {
        started: bool = false,
        parent: ?*Box = null,
        children: struct { Inner },

        pub const transparent = true;
    };
}

pub const Interaction = struct {
    hovered: bool = false,
    pressed: bool = false,
    focused: bool = false,
    focus_visible: bool = false,
};

pub fn ComponentNode(Component: type) type {
    return struct {
        state: Component,
        interaction: Interaction = .{},
        children: struct { NodeOf(@TypeOf(Component.view)) },

        pub const transparent = true;
    };
}

pub fn NodeAt(View: type, comptime path: []const usize) type {
    return NodeOf(ViewAt(View, path));
}

pub fn nodeAt(
    View: type,
    root: *NodeOf(View),
    comptime path: []const usize,
) *NodeAt(View, path) {
    if (path.len == 0) return root;

    const Next = ViewAt(View, path[0..1]);

    return nodeAt(Next, &root.children[path[0]], path[1..]);
}
