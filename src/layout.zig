const gfx = @import("gfx");

const geometry = @import("geometry.zig");
const Bounds = geometry.Bounds;
const Constraint = geometry.Constraint;
const Extent = geometry.Extent;
const Point = geometry.Point;
const pass = @import("layout.zig");
const Runtime = @import("runtime.zig").Runtime;

pub const Box = struct {
    parent: ?*Box = null,
    at: Point = .{},
    size: Extent = .{},
    // No real constraint equals this one, so the first measure always runs.
    constraint: Constraint = .{ .max = .{
        .width = -1,
        .height = -1,
    } },
    dirty: bool = true,
    below: bool = false,
    generation: u32 = 0,
};

pub fn invalidate(box: *Box) void {
    box.dirty = true;

    var up = box.parent;
    while (up) |outer| {
        if (outer.below) return;

        outer.below = true;
        up = outer.parent;
    }
}

pub fn isTransparent(Node: type) bool {
    return @hasDecl(Node, "transparent");
}

pub fn boxOf(node: anytype) *Box {
    if (comptime isTransparent(@TypeOf(node.*)))
        return boxOf(&node.children[0]);

    return &node.box;
}

pub fn flexOf(node: anytype) f32 {
    const Node = @TypeOf(node.*);
    if (comptime @hasDecl(Node, "flex")) return node.flex();
    if (comptime isTransparent(Node)) return flexOf(&node.children[0]);

    return 0;
}

pub fn isAbsent(node: anytype) bool {
    const Node = @TypeOf(node.*);
    if (comptime @hasDecl(Node, "absent")) return node.absent();
    if (comptime isTransparent(Node)) return isAbsent(&node.children[0]);

    return false;
}

// `node` and `box` count in bytes from the start of the node around the child.
pub const Slot = struct {
    node: usize,
    box: usize,
    measure: *const fn (*anyopaque, *Runtime, Constraint) Extent,
    flex: ?*const fn (*anyopaque) f32,
    absent: ?*const fn (*anyopaque) bool,
};

fn Erased(Node: type) type {
    return struct {
        fn cast(raw: *anyopaque) *Node {
            return @ptrCast(@alignCast(raw));
        }

        fn measure(raw: *anyopaque, rt: *Runtime, constraint: Constraint) Extent {
            return pass.measure(cast(raw), rt, constraint);
        }

        fn flex(raw: *anyopaque) f32 {
            return flexOf(cast(raw));
        }

        fn absent(raw: *anyopaque) bool {
            return isAbsent(cast(raw));
        }
    };
}

fn First(Node: type) type {
    return @FieldType(@FieldType(Node, "children"), "0");
}

fn mayAnswer(Node: type, comptime question: []const u8) bool {
    if (@hasDecl(Node, question)) return true;

    return isTransparent(Node) and mayAnswer(First(Node), question);
}

fn boxOffset(Node: type) usize {
    if (!isTransparent(Node)) return @offsetOf(Node, "box");

    const inside = @offsetOf(Node, "children") + @offsetOf(
        @FieldType(Node, "children"),
        "0",
    );

    return inside + boxOffset(First(Node));
}

pub fn slotsOf(Node: type) [@typeInfo(@FieldType(Node, "children")).@"struct".field_types.len]Slot {
    @setEvalBranchQuota(1_000_000);

    const Inner = @FieldType(Node, "children");
    const info = @typeInfo(Inner).@"struct";
    var slots: [info.field_types.len]Slot = undefined;

    for (info.field_types, info.field_names, &slots) |Child, name, *slot| {
        const start = @offsetOf(Node, "children") + @offsetOf(Inner, name);
        const erased = Erased(Child);

        slot.* = .{
            .node = start,
            .box = start + boxOffset(Child),
            .measure = erased.measure,
            .flex = if (mayAnswer(Child, "flex")) erased.flex else null,
            .absent = if (mayAnswer(Child, "absent")) erased.absent else null,
        };
    }

    return slots;
}

pub fn measure(node: anytype, rt: *Runtime, constraint: Constraint) Extent {
    const Node = @TypeOf(node.*);
    if (comptime isTransparent(Node))
        return measure(&node.children[0], rt, constraint);

    const box = &node.box;
    if (box.generation == rt.generation and !box.dirty and constraint.eql(box.constraint)) {
        if (!box.below) return box.size;

        // Only what is inside changed. When that keeps its size, this node
        // keeps its own and the nodes around it are left alone.
        box.below = false;
        if (!refreshInside(node, rt)) return box.size;
    }

    box.constraint = constraint;
    box.generation = rt.generation;
    box.size = node.measure(rt, constraint);
    box.dirty = false;
    box.below = false;
    if (comptime @hasDecl(Node, "layout")) node.layout();

    return box.size;
}

fn refreshInside(node: anytype, rt: *Runtime) bool {
    const Node = @TypeOf(node.*);
    if (comptime @hasDecl(Node, "refresh")) return node.refresh(rt);

    var resized = false;
    inline for (0..node.children.len) |i|
        resized = refresh(&node.children[i], rt) or resized;

    return resized;
}

pub fn refresh(node: anytype, rt: *Runtime) bool {
    if (comptime isTransparent(@TypeOf(node.*)))
        return refresh(&node.children[0], rt);

    const box = &node.box;
    if (box.generation == rt.generation and !box.dirty and !box.below) return false;

    const before = box.size;
    const after = measure(node, rt, box.constraint);

    return !before.eql(after);
}

pub const Deferred = struct {
    node: *anyopaque,
    at: Point,
    draw: *const fn (*anyopaque, *Painter, Point) void,
};

pub const Painter = struct {
    canvas: *gfx.Canvas,
    rt: *Runtime,
    previous: Bounds = .{},
    front: [32]Deferred = undefined,
    front_len: usize = 0,

    pub fn later(self: *Painter, deferred: Deferred) void {
        if (self.front_len == self.front.len) return;

        self.front[self.front_len] = deferred;
        self.front_len += 1;
    }

    pub fn finish(self: *Painter) void {
        var next: usize = 0;
        while (next < self.front_len) : (next += 1) {
            const deferred = self.front[next];
            deferred.draw(deferred.node, self, deferred.at);
        }
    }
};

pub fn paint(node: anytype, painter: *Painter, origin: Point) void {
    const Node = @TypeOf(node.*);
    if (comptime isTransparent(Node))
        return paint(&node.children[0], painter, origin);

    const at = origin.plus(node.box.at);
    if (comptime @hasDecl(Node, "paint"))
        node.paint(painter, at)
    else
        paintInside(node, painter, at);
}

pub fn paintInside(node: anytype, painter: *Painter, at: Point) void {
    inline for (0..node.children.len) |i| {
        if (comptime mayFloat(@TypeOf(node.children[i]))) {
            painter.previous = if (i == 0)
                .{
                    .x = at.x,
                    .y = at.y,
                    .width = node.box.size.width,
                    .height = node.box.size.height,
                }
            else
                boundsOf(&node.children[i - 1], at);
        }

        paint(&node.children[i], painter, at);
    }
}

fn boundsOf(node: anytype, origin: Point) Bounds {
    const Node = @TypeOf(node.*);
    if (comptime isTransparent(Node)) return boundsOf(&node.children[0], origin);

    const at = origin.plus(node.box.at);

    if (comptime @hasDecl(Node, "overflows"))
        return boundsOf(&node.children[0], at);

    return .{
        .x = at.x,
        .y = at.y,
        .width = node.box.size.width,
        .height = node.box.size.height,
    };
}

fn regionMayFloat(Pointer: type) bool {
    const Held = @typeInfo(Pointer).pointer.child;

    return mayFloat(@FieldType(Held, "node"));
}

pub fn mayFloat(Node: type) bool {
    @setEvalBranchQuota(1_000_000);

    if (@hasDecl(Node, "floats")) return true;

    if (@hasField(Node, "children")) {
        for (@typeInfo(@FieldType(Node, "children")).@"struct".field_types) |Child|
            if (mayFloat(Child)) return true;
    }

    if (@hasField(Node, "contents")) {
        for (@typeInfo(@FieldType(Node, "contents")).@"struct".field_types) |Held|
            if (regionMayFloat(@typeInfo(Held).optional.child)) return true;
    }

    if (@hasField(Node, "rows")) {
        const Rows = @FieldType(@FieldType(Node, "rows"), "items");
        const Row = @typeInfo(Rows).pointer.child;
        if (regionMayFloat(@FieldType(Row, "region"))) return true;
    }

    return false;
}
