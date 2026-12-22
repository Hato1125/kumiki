const std = @import("std");
const window = @import("window");
const DragData = window.DragData;

const Interaction = @import("blueprint.zig").Interaction;
const Runtime = @import("runtime.zig").Runtime;
const task = @import("task.zig");

const Access = enum {
    read,
    write,
};

fn Pointers(comptime Types: anytype, comptime access: Access) type {
    var pointers: [Types.len]type = undefined;
    for (0..Types.len) |i| {
        const T: type = Types[i];
        if (@typeInfo(T) != .@"struct")
            @compileError("state is a struct, so wrap " ++ @typeName(T));

        pointers[i] = if (access == .read) *const T else *T;
    }

    return @Tuple(&pointers);
}

fn indexIn(T: type, comptime Types: anytype) usize {
    for (0..Types.len) |i|
        if (Types[i] == T) return i;

    @compileError(@typeName(T) ++ " is not declared in the parameter");
}

pub fn Reads(comptime types: anytype) type {
    return struct {
        pointers: Pointers(types, .read),

        pub const reads = types;

        pub fn get(self: @This(), T: type) *const T {
            return self.pointers[comptime indexIn(T, types)];
        }
    };
}

pub fn Writes(comptime types: anytype) type {
    for (0..types.len) |i| {
        if (types[i] == Interaction)
            @compileError("ui.Interaction is written by kumiki only");
    }

    return struct {
        pointers: Pointers(types, .write),
        found: [types.len]task.Found,
        rt: *Runtime,

        pub const writes = types;

        pub fn get(self: @This(), T: type) *T {
            return self.pointers[comptime indexIn(T, types)];
        }

        pub fn handle(self: @This(), T: type) ?task.Handle(T) {
            return .init(self.rt, self.found[comptime indexIn(T, types)]);
        }
    };
}

pub const Context = struct {
    rt: *Runtime,
    arena: *std.heap.ArenaAllocator,
    site: ?*anyopaque = null,
    find: ?task.Finder = null,
    handler: ?usize = null,

    // `spec.action` runs on another thread, so it must not touch state.
    pub fn run(self: Context, spec: anytype) void {
        std.debug.assert(self.rt.in_handler and self.find != null);

        task.start(self, spec);
    }

    // The text is good until the function that asked for it runs again.
    pub fn print(
        self: Context,
        comptime format: []const u8,
        args: anytype,
    ) []const u8 {
        return self.arena.allocator().print(format, args) catch "";
    }

    pub fn now(self: Context) f64 {
        return self.rt.now;
    }

    pub fn focus(self: Context) void {
        self.rt.events.wanted = self.handler;
    }

    // Works only in a handler of a key or a button that was pressed.
    pub fn copy(self: Context, text: []const u8) void {
        self.rt.copy(text);
    }

    pub fn paste(self: Context) []const u8 {
        return self.rt.paste();
    }

    // Works only in a handler of the pointer while a button is held. Once it
    // returns true, a cancel arrives instead of the release.
    pub fn drag(self: Context, data: DragData) bool {
        return self.rt.drag(data);
    }
};

pub const Param = union(enum) {
    context,
    extra,
    own_read: type,
    own_write: type,
    reads: type,
    writes: type,
};

pub fn classify(
    Given: type,
    Extra: type,
    comptime index: usize,
) Param {
    if (Given == Context) return .context;
    if (Given == Extra) return .extra;

    switch (@typeInfo(Given)) {
        .@"struct" => {
            if (@hasDecl(Given, "reads")) return .{ .reads = Given };
            if (@hasDecl(Given, "writes")) return .{ .writes = Given };
        },
        .pointer => |pointer| {
            if (index == 0 and pointer.size == .one and @typeInfo(pointer.child) == .@"struct") {
                return if (pointer.attrs.@"const")
                    .{ .own_read = pointer.child }
                else
                    .{ .own_write = pointer.child };
            }
        },
        else => {},
    }

    @compileError(
        "a parameter of type " ++ @typeName(Given) ++ " is not filled in: take the own state first, ui.Reads, ui.Writes or ui.Context",
    );
}

pub fn Returns(comptime func: anytype) type {
    return @typeInfo(@TypeOf(func)).@"fn".return_type orelse @compileError(
        "the function must name its return type",
    );
}

pub fn Params(comptime func: anytype) []const ?type {
    return @typeInfo(@TypeOf(func)).@"fn".param_types;
}
