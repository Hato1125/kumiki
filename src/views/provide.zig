const blueprint = @import("../blueprint.zig");
const modifiers = @import("../modifiers.zig");
const Returns = @import("../state.zig").Returns;

fn Providing(comptime func: anytype) type {
    return struct {
        pub const Values: type = struct {};
        pub const effects = .{};
        pub const provides = func;

        pub fn Node(Inner: type) type {
            return struct {
                state: Returns(func),
                started: bool = false,
                children: struct { Inner },

                pub const transparent = true;
            };
        }
    };
}

fn Provided(Given: type, comptime func: anytype) type {
    const Spec: type = Providing(func);
    const Child = @FieldType(blueprint.Children(Given), "0");

    return modifiers.Wrapped(Spec, Child, blueprint.Unbound(Spec.Values));
}

pub fn provide(
    comptime func: anytype,
    content: anytype,
) Provided(@TypeOf(.{content}), func) {
    return .{ .children = blueprint.children(.{content}) };
}
