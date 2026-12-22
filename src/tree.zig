const std = @import("std");

const blueprint = @import("blueprint.zig");
const ChildViews = blueprint.ChildViews;
const Interaction = blueprint.Interaction;
const NodeOf = blueprint.NodeOf;
const SourceOf = blueprint.SourceOf;
const ViewAt = blueprint.ViewAt;
const kindOf = blueprint.kindOf;
const nodeAt = blueprint.nodeAt;
const events = @import("events.zig");
const Entry = events.Entry;
const Signal = events.Signal;
const Stops = events.Stops;
const Trail = events.Trail;
const geometry = @import("geometry.zig");
const Point = geometry.Point;
const input = @import("input.zig");
const layout = @import("layout.zig");
const Box = layout.Box;
const motion = @import("motion.zig");
const Motion = motion.Motion;
const Runtime = @import("runtime.zig").Runtime;
const state = @import("state.zig");
const Context = state.Context;
const task = @import("task.zig");

const word_bits = @bitSizeOf(usize);

fn setBit(words: []usize, index: usize) void {
    words[index / word_bits] |= @as(usize, 1) << @intCast(index % word_bits);
}

fn clearBit(words: []usize, index: usize) void {
    words[index / word_bits] &= ~(@as(usize, 1) << @intCast(index % word_bits));
}

fn firstBit(words: []const usize) ?usize {
    for (words, 0..) |word, i|
        if (word != 0) return i * word_bits + @ctz(word);

    return null;
}

fn anyBit(words: []const usize) bool {
    for (words) |word|
        if (word != 0) return true;

    return false;
}

pub const Header = struct {
    parent: ?*Header = null,
    bit: usize = 0,
    redo: []usize,
    active: []usize,
    extra: ?*const anyopaque = null,
    ticket: ?*task.Ticket = null,

    pub fn ticketFor(self: *Header, allocator: std.mem.Allocator) ?*task.Ticket {
        if (self.ticket == null) {
            const ticket = allocator.create(task.Ticket) catch return null;
            ticket.* = .{};
            self.ticket = ticket;
        }

        return self.ticket;
    }

    pub fn mark(self: *Header, mask: []const usize) void {
        for (self.redo, mask) |*word, wanted| word.* |= wanted;

        var inner = self;
        while (inner.parent) |outer| {
            setBit(outer.redo, inner.bit);
            inner = outer;
        }
    }

    fn keepMoving(self: *Header, index: usize) void {
        setBit(self.active, index);

        var inner = self;
        while (inner.parent) |outer| {
            setBit(outer.active, inner.bit);
            inner = outer;
        }
    }
};

pub const Around = struct {
    header: ?*Header = null,
    box: ?*Box = null,
    extra: ?*const anyopaque = null,
};

const Ref = struct {
    free: bool = false,
    index: usize,
    interaction: bool = false,
};

const Owner = struct {
    T: type,
    path: []const usize,
    provided: bool = false,
};

const BindingKind = enum {
    choose,
    dynamic,
    inner,
    provide,
    relay,
    source,
    value,
};

const Binding = struct {
    kind: BindingKind,
    path: []const usize,
    slot: usize = 0,
    reads: []const Ref = &.{},
    arena: ?usize = null,
    motion: ?usize = null,
};

const Plan = struct {
    bindings: []const Binding = &.{},
    owners: []const Owner = &.{},
    Free: []const type = &.{},
    Motions: []const type = &.{},
    arenas: usize = 0,
};

const Use = struct {
    Reads: []const type = &.{},
    Writes: []const type = &.{},
    context: bool = false,
};

fn useOf(Extra: type, comptime func: anytype) Use {
    var use: Use = .{};

    for (state.Params(func), 0..) |Param, i| {
        const Given: type = Param orelse @compileError("a parameter needs a type, not anytype");

        switch (state.classify(Given, Extra, i)) {
            .context => use.context = true,
            .extra => {},
            .own_read => |T| use.Reads = use.Reads ++ [_]type{T},
            .own_write => |T| use.Writes = use.Writes ++ [_]type{T},
            .reads => |Wanted| for (0..Wanted.reads.len) |at| {
                use.Reads = use.Reads ++ [_]type{Wanted.reads[at]};
            },
            .writes => |Wanted| for (0..Wanted.writes.len) |at| {
                use.Writes = use.Writes ++ [_]type{Wanted.writes[at]};
            },
        }
    }

    return use;
}

pub fn HandlerOf(View: type) ?type {
    if (!@hasDecl(View, "spec")) return null;
    if (!@hasDecl(View.spec, "handler")) return null;

    return View.spec;
}

fn takesFocus(View: type) bool {
    if (HandlerOf(View)) |Handler|
        return switch (Handler.handles) {
            .input, .key, .tap => true,
            else => false,
        };

    return false;
}

fn takesFocusInside(View: type) bool {
    if (OnlyView(View)) |Child|
        return takesFocus(Child) or takesFocusInside(Child);

    return false;
}

fn OnlyView(View: type) ?type {
    if (kindOf(View) != .view or ChildViews(View).len != 1) return null;
    if (kindOf(ChildViews(View)[0]) != .view) return null;

    return ChildViews(View)[0];
}

fn ProviderOf(View: type) ?type {
    if (!@hasDecl(View, "spec")) return null;
    if (!@hasDecl(View.spec, "provides")) return null;

    return View.spec;
}

fn startsWith(comptime path: []const usize, comptime start: []const usize) bool {
    if (start.len >= path.len) return false;
    return std.mem.eql(usize, path[0..start.len], start);
}

fn nearest(
    T: type,
    comptime owners: []const Owner,
    comptime path: []const usize,
) ?usize {
    var best: ?usize = null;

    for (owners, 0..) |owner, i| {
        if (!startsWith(path, owner.path)) continue;
        if (T != Interaction and owner.T != T) continue;
        if (T == Interaction and owner.provided) continue;

        if (best == null or owner.path.len > owners[best.?].path.len)
            best = i;
    }

    return best;
}

fn indexOfType(T: type, comptime Types: []const type) ?usize {
    for (Types, 0..) |Have, i|
        if (Have == T) return i;

    return null;
}

fn resolve(T: type, comptime path: []const usize, plan: *Plan) Ref {
    const interaction = T == Interaction;
    if (nearest(T, plan.owners, path)) |index| {
        return .{
            .index = index,
            .interaction = interaction,
        };
    }

    const index = indexOfType(T, plan.Free) orelse added: {
        plan.Free = plan.Free ++ [_]type{T};

        break :added plan.Free.len - 1;
    };

    return .{
        .free = true,
        .index = index,
        .interaction = interaction,
    };
}

fn resolveAll(
    comptime Types: []const type,
    comptime path: []const usize,
    plan: *Plan,
) []const Ref {
    var refs: []const Ref = &.{};
    for (Types) |T| refs = refs ++ [_]Ref{resolve(T, path, plan)};

    return refs;
}

fn addBinding(
    plan: *Plan,
    Extra: type,
    comptime binding: Binding,
    comptime funcs: anytype,
) void {
    var added = binding;
    var context = false;

    for (0..funcs.len) |i| {
        const use = useOf(Extra, funcs[i]);
        if (use.Writes.len > 0) {
            @compileError(
                "a function that decides a value or a view cannot change state, so it takes neither *T nor ui.Writes",
            );
        }

        added.reads = added.reads ++ resolveAll(use.Reads, binding.path, plan);
        context = context or use.context;
    }

    if (context) {
        added.arena = plan.arenas;
        plan.arenas += 1;
    }

    plan.bindings = plan.bindings ++ [_]Binding{added};
}

pub fn RelayKeys(View: type) []const type {
    comptime {
        var Keys: []const type = &.{};

        for (@typeInfo(View.Contents).@"struct".field_types) |Content| {
            for (planOf(Content).Free) |T| {
                if (indexOfType(T, Keys) == null) Keys = Keys ++ [_]type{T};
            }
        }

        return Keys;
    }
}

fn scan(View: type, comptime path: []const usize, plan: *Plan) void {
    switch (kindOf(View)) {
        .component => {
            plan.owners = plan.owners ++ [_]Owner{.{
                .T = View,
                .path = path,
            }};
            scan(@TypeOf(View.view), path ++ [_]usize{0}, plan);
        },
        .dynamic => {
            addBinding(plan, View.Extra, .{
                .kind = .dynamic,
                .path = path,
            }, .{View.call});
            scan(View.Content, path ++ [_]usize{0}, plan);
        },
        .view => {
            scanValues(View, path, plan);

            if (ProviderOf(View)) |Provider| {
                addBinding(plan, void, .{
                    .kind = .provide,
                    .path = path,
                    .slot = plan.owners.len,
                }, .{Provider.provides});
                plan.owners = plan.owners ++ [_]Owner{.{
                    .T = state.Returns(Provider.provides),
                    .path = path,
                    .provided = true,
                }};
            }

            if (HandlerOf(View)) |Handler| {
                const use = useOf(Handler.Event, Handler.handler);
                _ = resolveAll(use.Reads, path, plan);
                _ = resolveAll(use.Writes, path, plan);
            }

            for (ChildViews(View), 0..) |Child, i|
                scan(Child, path ++ [_]usize{i}, plan);
        },
        .list, .select, .when => {
            scanValues(View, path, plan);
            addBinding(plan, void, .{
                .kind = if (kindOf(View) == .list) .source else .choose,
                .path = path,
            }, .{View.call});

            for (RelayKeys(View), 0..) |T, slot| {
                plan.bindings = plan.bindings ++ [_]Binding{.{
                    .kind = .relay,
                    .path = path,
                    .slot = slot,
                    .reads = &.{resolve(T, path, plan)},
                }};
            }

            plan.bindings = plan.bindings ++ [_]Binding{.{
                .kind = .inner,
                .path = path,
            }};
        },
    }
}

fn scanValues(View: type, comptime path: []const usize, plan: *Plan) void {
    const marks = @typeInfo(View.Bound).@"struct".field_types;
    const values = @typeInfo(View.Values).@"struct".field_types;

    for (marks, values, 0..) |Mark, Value, slot| {
        const Call: type = SourceOf(Mark) orelse continue;
        var binding: Binding = .{
            .kind = .value,
            .path = path,
            .slot = slot,
        };

        if (!blueprint.isMoving(Mark)) {
            addBinding(plan, void, binding, .{Call.call});
            continue;
        }

        binding.motion = plan.Motions.len;
        plan.Motions = plan.Motions ++ [_]type{motion.Moving(Value)};
        if (@hasDecl(Mark.Pace, "call")) {
            addBinding(plan, void, binding, .{
                Call.call,
                Mark.Pace.call,
            });
        } else {
            addBinding(plan, void, binding, .{Call.call});
        }
    }
}

fn overflows(View: type) bool {
    @setEvalBranchQuota(1_000_000);

    switch (kindOf(View)) {
        .component, .dynamic => {},
        .list, .select, .when => {
            for (@typeInfo(View.Contents).@"struct".field_types) |Content|
                if (overflows(Content)) return true;

            return false;
        },
        .view => if (@hasDecl(View.Node, "overflows")) return true,
    }

    for (ChildViews(View)) |Child|
        if (overflows(Child)) return true;

    return false;
}

fn watchesSize(View: type) bool {
    @setEvalBranchQuota(1_000_000);

    const inner = switch (kindOf(View)) {
        .component, .dynamic, .view => ChildViews(View),
        .list, .select, .when => @typeInfo(View.Contents).@"struct".field_types,
    };
    if (kindOf(View) == .view) {
        if (HandlerOf(View)) |Handler|
            if (Handler.handles == .size) return true;
    }

    for (inner) |Child|
        if (watchesSize(Child)) return true;

    return false;
}

pub fn planOf(View: type) Plan {
    @setEvalBranchQuota(1_000_000);

    var plan: Plan = .{};
    scan(View, &.{}, &plan);

    return plan;
}

fn wordsFor(comptime bits: usize) usize {
    return @max(1, (bits + word_bits - 1) / word_bits);
}

fn Mask(View: type) type {
    return [wordsFor(Region(View).plan.bindings.len)]usize;
}

fn Masks(View: type) type {
    const plan = Region(View).plan;

    return struct {
        all: Mask(View),
        owner: [plan.owners.len]Mask(View),
        interaction: [plan.owners.len]Mask(View),
        free: [plan.Free.len]Mask(View),
    };
}

fn masksOf(View: type) Masks(View) {
    @setEvalBranchQuota(1_000_000);

    const plan = Region(View).plan;
    const empty: Mask(View) = @splat(0);
    var masks: Masks(View) = .{
        .all = empty,
        .owner = @splat(empty),
        .interaction = @splat(empty),
        .free = @splat(empty),
    };

    for (plan.bindings, 0..) |binding, index| {
        setBit(&masks.all, index);

        for (binding.reads) |ref| {
            const mask = if (ref.free)
                &masks.free[ref.index]
            else if (ref.interaction)
                &masks.interaction[ref.index]
            else
                &masks.owner[ref.index];

            setBit(mask, index);
        }
    }

    return masks;
}

pub fn Region(View: type) type {
    const planned = planOf(View);
    const words = wordsFor(planned.bindings.len);

    return struct {
        header: Header,
        redo: [words]usize,
        active: [words]usize,
        arenas: [planned.arenas]std.heap.ArenaAllocator,
        motions: @Tuple(planned.Motions),
        node: NodeOf(View),

        pub const plan = planned;
    };
}

fn setDefaults(node: anytype) void {
    const info = @typeInfo(@TypeOf(node.*)).@"struct";

    inline for (info.field_names, info.field_types, info.field_attrs) |name, Field, attrs| {
        if (attrs.defaultValue(Field)) |value| @field(node, name) = value;
    }
}

pub fn Site(View: type, Parent: type, comptime host: usize) type {
    return struct {
        region: *Region(View),
        rt: *Runtime,

        const Self = @This();

        pub const Shown: type = View;
        pub const plan = Region(View).plan;
        pub const masks = masksOf(View);

        comptime {
            if (Parent == void and plan.Free.len > 0) {
                @compileError(
                    "no component of type " ++ @typeName(plan.Free[0]) ++ " is around the view that asks for it",
                );
            }
        }

        pub fn create(
            rt: *Runtime,
            around: Around,
            seed: View,
        ) std.mem.Allocator.Error!*Region(View) {
            const region = try rt.allocator.create(Region(View));
            region.header = .{
                .parent = around.header,
                .bit = host,
                .redo = &region.redo,
                .active = &region.active,
                .extra = around.extra,
            };
            region.redo = masks.all;
            region.active = @splat(0);
            for (&region.arenas) |*arena| arena.* = .init(rt.allocator);
            inline for (0..plan.Motions.len) |i| region.motions[i] = .{};

            const site: Self = .{
                .region = region,
                .rt = rt,
            };
            site.start(&.{}, seed, around.box);
            site.process();

            return region;
        }

        pub fn destroy(self: Self) void {
            self.rt.events.forget(self.region);
            if (self.region.header.ticket) |ticket| {
                ticket.alive = false;
                ticket.release(self.rt.allocator);
            }
            self.stop(&.{});
            for (&self.region.arenas) |*arena| arena.deinit();
            self.rt.allocator.destroy(self.region);
        }

        fn Inside(comptime path: []const usize, comptime which: usize) type {
            const Content = blueprint.FieldAt(ViewAt(View, path).Contents, which);

            return Site(Content, Self, innerOf(path));
        }

        fn innerOf(comptime path: []const usize) usize {
            for (plan.bindings, 0..) |binding, index| {
                if (binding.kind == .inner and std.mem.eql(usize, binding.path, path))
                    return index;
            }

            unreachable;
        }

        fn start(
            self: Self,
            comptime path: []const usize,
            seed: ViewAt(View, path),
            parent: ?*Box,
        ) void {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);

            switch (comptime kindOf(Target)) {
                .component => {
                    node.state = seed;
                    node.interaction = .{};
                    self.start(path ++ [_]usize{0}, Target.view, parent);
                },
                .dynamic => {
                    node.started = false;
                    node.parent = parent;
                },
                .view => {
                    const Node = @TypeOf(node.*);
                    setDefaults(node);
                    if (comptime @hasField(Node, "values")) node.values = seed.values;

                    const transparent = comptime layout.isTransparent(Node);
                    if (!transparent) node.box.parent = parent;
                    const around = if (transparent) parent else &node.box;

                    inline for (0..comptime ChildViews(Target).len) |i|
                        self.start(path ++ [_]usize{i}, seed.children[i], around);
                },
                .list, .select, .when => {
                    setDefaults(node);
                    node.values = seed.values;
                    node.box.parent = parent;
                    node.seed = seed;
                },
            }
        }

        fn assign(
            self: Self,
            comptime path: []const usize,
            seed: ViewAt(View, path),
        ) void {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);

            switch (comptime kindOf(Target)) {
                .component, .dynamic => {},
                .view => {
                    self.assignValues(path, seed);
                    inline for (0..comptime ChildViews(Target).len) |i|
                        self.assign(path ++ [_]usize{i}, seed.children[i]);
                },
                .list, .select, .when => {
                    self.assignValues(path, seed);
                    node.seed = seed;
                },
            }
        }

        fn assignValues(
            self: Self,
            comptime path: []const usize,
            seed: ViewAt(View, path),
        ) void {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);
            const names = @typeInfo(Target.Values).@"struct".field_names;
            const marks = @typeInfo(Target.Bound).@"struct".field_types;

            inline for (names, marks) |name, Mark| {
                if (comptime SourceOf(Mark) == null)
                    self.write(Target, node, name, @field(seed.values, name));
            }
        }

        fn stop(self: Self, comptime path: []const usize) void {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);

            switch (comptime kindOf(Target)) {
                .component => self.stop(path ++ [_]usize{0}),
                .dynamic => if (node.started) self.stop(path ++ [_]usize{0}),
                .view => {
                    if (comptime @hasDecl(@TypeOf(node.*), "deinit"))
                        node.deinit(self.rt);

                    inline for (0..comptime ChildViews(Target).len) |i|
                        self.stop(path ++ [_]usize{i});
                },
                .select, .when => {
                    inline for (0..node.contents.len) |which| {
                        if (node.contents[which]) |content|
                            self.shownAt(path, which, content).destroy();
                    }
                },
                .list => self.stopRows(path),
            }
        }

        fn shownAt(
            self: Self,
            comptime path: []const usize,
            comptime which: usize,
            content: *Region(Inside(path, which).Shown),
        ) Inside(path, which) {
            return .{
                .region = content,
                .rt = self.rt,
            };
        }

        fn up(self: Self) Parent {
            const outer: *Region(Parent.Shown) = @alignCast(
                @fieldParentPtr("header", self.region.header.parent.?),
            );

            return .{
                .region = outer,
                .rt = self.rt,
            };
        }

        fn refFor(T: type, comptime path: []const usize) Ref {
            @setEvalBranchQuota(1_000_000);

            const interaction = T == Interaction;
            if (nearest(T, plan.owners, path)) |index| {
                return .{
                    .index = index,
                    .interaction = interaction,
                };
            }

            const index = indexOfType(T, plan.Free) orelse @compileError(
                "no component of type " ++ @typeName(T) ++ " is around the view",
            );

            return .{
                .free = true,
                .index = index,
                .interaction = interaction,
            };
        }

        fn above(comptime ref: Ref) Ref {
            const at = Parent.plan.bindings[host].path;

            return Parent.refFor(plan.Free[ref.index], at);
        }

        fn Held(comptime ref: Ref) type {
            if (ref.interaction) return Interaction;
            if (ref.free) return plan.Free[ref.index];

            return plan.owners[ref.index].T;
        }

        fn pointer(self: Self, comptime ref: Ref) *Held(ref) {
            if (ref.free) return self.up().pointer(comptime above(ref));

            const owner = plan.owners[ref.index];
            const node = nodeAt(View, &self.region.node, owner.path);

            return if (ref.interaction) &node.interaction else &node.state;
        }

        fn mark(self: Self, comptime ref: Ref) void {
            if (ref.free) return self.up().mark(comptime above(ref));
            if (comptime plan.owners[ref.index].provided)
                @compileError(@typeName(Held(ref)) ++ " comes from ui.provide, so a handler cannot change it");

            const mask = if (ref.interaction)
                &masks.interaction[ref.index]
            else
                &masks.owner[ref.index];

            self.region.header.mark(mask);
            self.rt.wants_frame = true;
        }

        fn invoke(
            self: Self,
            comptime func: anytype,
            comptime path: []const usize,
            cx: Context,
            extra: anytype,
        ) state.Returns(func) {
            const Extra = @TypeOf(extra);
            var args: std.meta.ArgsTuple(@TypeOf(func)) = undefined;

            inline for (comptime state.Params(func), 0..) |Param, i| {
                args[i] = switch (comptime state.classify(Param.?, Extra, i)) {
                    .context => cx,
                    .extra => extra,
                    .own_read, .own_write => |T| self.pointer(
                        comptime refFor(T, path),
                    ),
                    .reads => |Wanted| self.gather(Wanted, Wanted.reads, path),
                    .writes => |Wanted| self.gather(Wanted, Wanted.writes, path),
                };
            }

            return @call(.auto, func, args);
        }

        fn gather(
            self: Self,
            Wanted: type,
            comptime Types: anytype,
            comptime path: []const usize,
        ) Wanted {
            var wanted: Wanted = undefined;

            inline for (0..Types.len) |i| {
                const ref = comptime refFor(Types[i], path);
                wanted.pointers[i] = self.pointer(ref);
                if (comptime @hasField(Wanted, "found"))
                    wanted.found[i] = self.ledger(ref);
            }
            if (comptime @hasField(Wanted, "rt")) wanted.rt = self.rt;

            return wanted;
        }

        fn ledger(self: Self, comptime ref: Ref) task.Found {
            if (ref.free) return self.up().ledger(comptime above(ref));

            return .{
                .state = self.pointer(ref),
                .header = &self.region.header,
                .mask = &masks.owner[ref.index],
            };
        }

        fn Visible(comptime path: []const usize) []const type {
            @setEvalBranchQuota(1_000_000);

            var Types: []const type = &.{};

            for (plan.owners) |owner| {
                if (startsWith(path, owner.path) and indexOfType(owner.T, Types) == null)
                    Types = Types ++ [_]type{owner.T};
            }
            for (plan.Free) |T| {
                if (T != Interaction and indexOfType(T, Types) == null)
                    Types = Types ++ [_]type{T};
            }

            return Types;
        }

        fn finder(comptime path: []const usize) task.Finder {
            return struct {
                fn find(raw: *anyopaque, rt: *Runtime, id: []const u8) ?task.Found {
                    const site: Self = .{
                        .region = @ptrCast(@alignCast(raw)),
                        .rt = rt,
                    };

                    inline for (comptime Visible(path)) |T| {
                        if (std.mem.eql(u8, @typeName(T), id))
                            return site.ledger(comptime refFor(T, path));
                    }

                    return null;
                }
            }.find;
        }

        fn markWrites(
            self: Self,
            Extra: type,
            comptime func: anytype,
            comptime path: []const usize,
        ) void {
            const use = comptime useOf(Extra, func);

            inline for (use.Writes) |T| self.mark(comptime refFor(T, path));
        }

        fn write(
            self: Self,
            Target: type,
            node: anytype,
            comptime name: []const u8,
            next: @FieldType(Target.Values, name),
        ) void {
            const Value = @FieldType(Target.Values, name);
            if (motion.same(Value, @field(node.values, name), next)) return;

            if (comptime @hasDecl(@TypeOf(node.*), "assign"))
                node.assign(self.rt, name, next)
            else
                @field(node.values, name) = next;

            switch (comptime @field(Target.effects, name)) {
                .measure => {
                    layout.invalidate(layout.boxOf(node));
                    self.rt.wants_layout = true;
                },
                .parent => {
                    const box = layout.boxOf(node);
                    layout.invalidate(box.parent orelse box);
                    self.rt.wants_layout = true;
                },
                .paint => {},
                .place => self.rt.wants_hover = true,
            }
            self.rt.wants_frame = true;
        }

        fn contextFor(self: Self, comptime binding: Binding) Context {
            const arena = if (binding.arena) |index|
                &self.region.arenas[index]
            else
                &self.rt.scratch;

            if (binding.arena != null) _ = arena.reset(.retain_capacity);

            return .{
                .rt = self.rt,
                .arena = arena,
            };
        }

        fn run(self: Self, comptime index: usize) void {
            const binding = plan.bindings[index];
            const path = binding.path;

            switch (binding.kind) {
                .value => self.runValue(index),
                .dynamic => {
                    const Target = ViewAt(View, path);
                    const node = nodeAt(View, &self.region.node, path);
                    const cx = self.contextFor(binding);
                    const extra = self.extraFor(Target);
                    const seed = self.invoke(Target.call, path, cx, extra);
                    const inner = path ++ [_]usize{0};

                    if (node.started) return self.assign(inner, seed);

                    self.start(inner, seed, node.parent);
                    node.started = true;
                },
                .choose => self.runChoose(index),
                .relay => self.runRelay(index),
                .inner => self.runInner(index),
                .provide => self.runProvide(index),
                .source => self.runSource(index),
            }
        }

        fn extraFor(self: Self, Target: type) Target.Extra {
            if (Target.Extra == void) return {};

            const element: *const Target.Item = @ptrCast(
                @alignCast(self.region.header.extra.?),
            );

            return if (Target.Extra == Target.Item) element.* else element;
        }

        fn runValue(self: Self, comptime index: usize) void {
            const binding = plan.bindings[index];
            const Target = ViewAt(View, binding.path);
            const node = nodeAt(View, &self.region.node, binding.path);
            const names = @typeInfo(Target.Values).@"struct".field_names;
            const name = names[binding.slot];
            const Value = @FieldType(Target.Values, name);
            const Mark = blueprint.FieldAt(Target.Bound, binding.slot);
            const Call: type = SourceOf(Mark).?;
            const cx = self.contextFor(binding);
            const given = self.invoke(Call.call, binding.path, cx, {});
            var next: Value = blueprint.coerce(Value, given);

            if (comptime blueprint.isMoving(Mark)) {
                const how: Motion = if (comptime @hasDecl(Mark.Pace, "fixed"))
                    Mark.Pace.fixed
                else
                    self.invoke(Mark.Pace.call, binding.path, cx, {});
                const moving = &self.region.motions[binding.motion.?];

                moving.retarget(how, next, self.rt.now);
                next = moving.at(how, self.rt.now);

                if (moving.running) {
                    self.region.header.keepMoving(index);
                    self.rt.wants_frame = true;
                } else {
                    clearBit(&self.region.active, index);
                }
            }

            self.write(Target, node, name, next);
        }

        fn runProvide(self: Self, comptime index: usize) void {
            const binding = plan.bindings[index];
            const Target = ViewAt(View, binding.path);
            const node = nodeAt(View, &self.region.node, binding.path);
            const cx = self.contextFor(binding);
            const next = self.invoke(Target.spec.provides, binding.path, cx, {});

            // Text in the arena was overwritten, so it cannot be compared.
            if (node.started and binding.arena == null and motion.same(@TypeOf(next), node.state, next))
                return;

            node.state = next;
            node.started = true;
            self.region.header.mark(&masks.owner[binding.slot]);
            self.rt.wants_frame = true;
        }

        fn runChoose(self: Self, comptime index: usize) void {
            const binding = plan.bindings[index];
            const path = binding.path;
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);
            const cx = self.contextFor(binding);
            const chosen: ?usize = Target.pick(
                self.invoke(Target.call, path, cx, {}),
            );
            if (self.isLeaving(node, chosen)) {
                self.region.header.keepMoving(index);
                self.rt.wants_frame = true;

                return;
            }

            clearBit(&self.region.active, index);
            if (chosen == node.shown) return;

            inline for (0..node.contents.len) |which| {
                if (node.contents[which]) |content| {
                    self.shownAt(path, which, content).destroy();
                    node.contents[which] = null;
                }
            }

            node.shown = chosen;
            inline for (0..node.contents.len) |which| {
                if (chosen == which) {
                    node.contents[which] = Inside(path, which).create(self.rt, .{
                        .header = &self.region.header,
                        .box = &node.box,
                    }, node.seed.contents[which]) catch null;
                }
            }

            layout.invalidate(&node.box);
            self.rt.wants_layout = true;
            self.rt.wants_frame = true;
        }

        fn isLeaving(self: Self, node: anytype, chosen: ?usize) bool {
            if (chosen != null or node.shown == null or node.values.linger <= 0) {
                node.leaving = null;

                return false;
            }

            const since = node.leaving orelse self.rt.now;
            node.leaving = since;

            return self.rt.now - since < node.values.linger;
        }

        fn runRelay(self: Self, comptime index: usize) void {
            const binding = plan.bindings[index];
            const path = binding.path;
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);
            const Key: type = comptime RelayKeys(Target)[binding.slot];

            if (comptime kindOf(Target) == .list)
                return self.relayRows(Key, path);

            inline for (0..node.contents.len) |which| {
                const Child = Inside(path, which);
                const found = comptime indexOfType(Key, Child.plan.Free);

                if (found) |free| {
                    if (node.contents[which]) |content|
                        content.header.mark(&Child.masks.free[free]);
                }
            }
        }

        fn runInner(self: Self, comptime index: usize) void {
            const path = plan.bindings[index].path;
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);
            var moving = false;

            if (comptime kindOf(Target) == .list) {
                moving = self.processRows(path);
            } else {
                inline for (0..node.contents.len) |which| {
                    if (node.contents[which]) |content| {
                        self.shownAt(path, which, content).process();
                        moving = moving or anyBit(&content.active);
                    }
                }
            }

            if (moving)
                setBit(&self.region.active, index)
            else
                clearBit(&self.region.active, index);
        }

        fn Rows(comptime path: []const usize) type {
            return Inside(path, 0);
        }

        fn row(
            self: Self,
            comptime path: []const usize,
            region: *Region(Rows(path).Shown),
        ) Rows(path) {
            return .{
                .region = region,
                .rt = self.rt,
            };
        }

        fn ownedKey(self: Self, Key: type, key: Key) Key {
            if (Key != []const u8) return key;

            // The element may change its text, so the row keeps a copy.
            return self.rt.allocator.dupe(u8, key) catch "";
        }

        fn freeKey(self: Self, Key: type, key: Key) void {
            if (Key == []const u8) self.rt.allocator.free(key);
        }

        fn findRow(rows: anytype, Key: type, key: Key, at: usize) ?usize {
            if (at < rows.len and !rows[at].kept and motion.same(Key, rows[at].key, key)) return at;

            return for (rows, 0..) |*held, was| {
                if (!held.kept and motion.same(Key, held.key, key)) break was;
            } else null;
        }

        fn runSource(self: Self, comptime index: usize) void {
            const binding = plan.bindings[index];
            const path = binding.path;
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);
            const cx = self.contextFor(binding);
            const items = self.invoke(Target.call, path, cx, {});
            const allocator = self.rt.allocator;
            const Row = @TypeOf(node.rows.items[0]);

            var next: std.ArrayList(Row) = .empty;
            next.ensureTotalCapacity(allocator, items.len) catch return;
            for (node.rows.items) |*held| held.kept = false;

            var changed = next.capacity == 0 and node.rows.items.len > 0;
            for (items, 0..) |*item, at| {
                const key = Target.keyOf(item, at);
                const found = findRow(node.rows.items, Target.Key, key, at);

                if (found) |was| {
                    const held = &node.rows.items[was];
                    held.kept = true;
                    held.region.header.extra = item;
                    held.region.header.mark(&Rows(path).masks.all);
                    next.appendAssumeCapacity(held.*);
                    changed = changed or was != at;
                    continue;
                }

                const region = Rows(path).create(self.rt, .{
                    .header = &self.region.header,
                    .box = &node.box,
                    .extra = item,
                }, .{}) catch continue;
                next.appendAssumeCapacity(.{
                    .region = region,
                    .key = self.ownedKey(Target.Key, key),
                    .kept = true,
                });
                changed = true;
            }

            for (node.rows.items) |held| {
                if (held.kept) continue;

                self.row(path, held.region).destroy();
                self.freeKey(Target.Key, held.key);
                changed = true;
            }

            node.rows.deinit(allocator);
            node.rows = next;
            if (!changed) return;

            layout.invalidate(&node.box);
            self.rt.wants_layout = true;
            self.rt.wants_frame = true;
        }

        fn stopRows(self: Self, comptime path: []const usize) void {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);

            for (node.rows.items) |held| {
                self.row(path, held.region).destroy();
                self.freeKey(Target.Key, held.key);
            }
            node.rows.deinit(self.rt.allocator);
        }

        fn relayRows(self: Self, Key: type, comptime path: []const usize) void {
            const node = nodeAt(View, &self.region.node, path);
            const free = comptime indexOfType(Key, Rows(path).plan.Free) orelse return;

            for (node.rows.items) |held|
                held.region.header.mark(&Rows(path).masks.free[free]);
        }

        fn processRows(self: Self, comptime path: []const usize) bool {
            const node = nodeAt(View, &self.region.node, path);
            var moving = false;

            for (node.rows.items) |held| {
                self.row(path, held.region).process();
                moving = moving or anyBit(&held.region.active);
            }

            return moving;
        }

        pub fn process(self: Self) void {
            const count = plan.bindings.len;
            if (count == 0) return;

            const redo = &self.region.redo;
            for (redo, self.region.active) |*word, moving| word.* |= moving;

            while (firstBit(redo)) |index| {
                clearBit(redo, index);

                switch (index) {
                    inline 0...count - 1 => |known| self.run(known),
                    else => unreachable,
                }
            }
        }

        pub fn isMoving(self: Self) bool {
            return anyBit(&self.region.active);
        }

        fn sender(
            comptime path: []const usize,
        ) *const fn (*anyopaque, *Runtime, Signal) bool {
            return struct {
                fn send(raw: *anyopaque, rt: *Runtime, signal: Signal) bool {
                    const site: Self = .{
                        .region = @ptrCast(@alignCast(raw)),
                        .rt = rt,
                    };

                    return site.receive(path, signal);
                }
            }.send;
        }

        fn ownerAt(comptime path: []const usize) usize {
            for (plan.owners, 0..) |owner, index|
                if (std.mem.eql(usize, owner.path, path)) return index;

            unreachable;
        }

        fn receive(self: Self, comptime path: []const usize, signal: Signal) bool {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);

            if (comptime kindOf(Target) == .component) {
                var next = node.interaction;
                switch (signal) {
                    .event => {},
                    .focused => |focus| {
                        next.focused = focus.on;
                        next.focus_visible = focus.visible;
                    },
                    .hovered => |on| next.hovered = on,
                    .pressed => |on| next.pressed = on,
                }
                if (std.meta.eql(next, node.interaction)) return true;

                node.interaction = next;
                self.region.header.mark(&masks.interaction[comptime ownerAt(path)]);
                self.rt.wants_frame = true;

                return true;
            }

            const Handler: type = comptime HandlerOf(Target).?;
            const event = switch (signal) {
                .event => |event| event,
                else => return false,
            };
            if (event != Handler.handles) return false;

            const cx: Context = .{
                .rt = self.rt,
                .arena = &self.rt.scratch,
                .site = self.region,
                .find = comptime finder(path),
                .handler = @intFromPtr(nodeAt(View, &self.region.node, path)),
            };
            const extra = if (Handler.Event != void)
                @field(event, @tagName(Handler.handles));
            const taken = self.invoke(Handler.handler, path, cx, extra);
            self.markWrites(Handler.Event, Handler.handler, path);

            return if (@TypeOf(taken) == bool) taken else true;
        }

        fn entry(
            self: Self,
            comptime path: []const usize,
            comptime kind: events.EntryKind,
            origin: Point,
        ) Entry {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);

            return .{
                .node = @intFromPtr(node),
                .kind = kind,
                .region = self.region,
                .origin = origin,
                .chord = if (comptime kind == .shortcut) HandlerOf(Target).?.keys else null,
                .send = comptime sender(path),
            };
        }

        fn watched(comptime path: []const usize) bool {
            return anyBit(&masks.interaction[ownerAt(path)]);
        }

        pub fn hit(
            self: Self,
            comptime path: []const usize,
            point: Point,
            origin: Point,
            trail: *Trail,
        ) bool {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);
            const first = path ++ [_]usize{0};

            switch (comptime kindOf(Target)) {
                .component => {
                    if (!self.hit(first, point, origin, trail)) return false;
                    if (comptime watched(path))
                        trail.push(self.entry(path, .component, origin));

                    return true;
                },
                .dynamic => return self.hit(first, point, origin, trail),
                .view => {},
                .list => return self.hitRows(path, point, origin, trail),
                .select, .when => {
                    if (node.leaving != null) return false;

                    const local = point.minus(node.box.at);
                    const at = origin.plus(node.box.at);
                    var inside = false;

                    inline for (0..node.contents.len) |which| {
                        if (node.contents[which]) |content| {
                            const shown = self.shownAt(path, which, content);
                            inside = shown.hit(&.{}, local, at, trail) or inside;
                        }
                    }

                    return inside;
                },
            }

            const Node = @TypeOf(node.*);
            if (comptime @hasDecl(Node, "floats")) return false;

            if (comptime HandlerOf(Target)) |Handler| {
                if (!self.hit(first, point, origin, trail)) return false;

                const at = origin.plus(layout.boxOf(node).at);
                trail.push(self.entry(path, .of(Handler.handles), at));

                return true;
            }
            if (comptime layout.isTransparent(Node)) {
                if (!self.hit(first, point, origin, trail)) return false;
                if (comptime @hasDecl(Node, "covers"))
                    trail.covered = trail.covered or node.values.cover;

                return true;
            }

            const local = point.minus(node.box.at);
            const at = origin.plus(node.box.at);
            const within = node.box.size.contains(local);
            if (!within and (comptime !overflows(Target) or @hasDecl(Node, "clips")))
                return false;

            // A hollow view is hit only where its content is, so that content on its way
            // out lets the pointer through.
            var inside = within and comptime !@hasDecl(Node, "hollow");

            comptime var index = ChildViews(Target).len;
            inline while (index > 0) {
                index -= 1;
                if (!trail.covered)
                    inside = self.hit(path ++ [_]usize{index}, local, at, trail) or inside;
            }

            return inside;
        }

        pub fn hitFloats(
            self: Self,
            comptime path: []const usize,
            point: Point,
            trail: *Trail,
        ) bool {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);
            const Node = @TypeOf(node.*);
            const first = path ++ [_]usize{0};
            if (comptime !layout.mayFloat(Node)) return false;

            switch (comptime kindOf(Target)) {
                .component => {
                    if (!self.hitFloats(first, point, trail)) return false;
                    if (comptime watched(path))
                        trail.push(self.entry(path, .component, .{}));

                    return true;
                },
                .dynamic => return self.hitFloats(first, point, trail),
                .view => {},
                .list => {
                    var index = node.rows.items.len;
                    while (index > 0) {
                        index -= 1;
                        const shown = self.row(path, node.rows.items[index].region);
                        if (shown.hitFloats(&.{}, point, trail)) return true;
                    }

                    return false;
                },
                .select, .when => {
                    if (node.leaving != null) return false;

                    inline for (0..node.contents.len) |which| {
                        if (node.contents[which]) |content| {
                            const shown = self.shownAt(path, which, content);
                            if (shown.hitFloats(&.{}, point, trail)) return true;
                        }
                    }

                    return false;
                },
            }

            if (comptime @hasDecl(Node, "floats")) {
                if (self.hitFloats(first, point, trail)) return true;

                const local = point.minus(node.shown_at);

                return self.hit(first, local, node.shown_at, trail);
            }

            comptime var index = ChildViews(Target).len;
            inline while (index > 0) {
                index -= 1;
                if (self.hitFloats(path ++ [_]usize{index}, point, trail)) {
                    if (comptime HandlerOf(Target)) |Handler|
                        trail.push(self.entry(path, .of(Handler.handles), .{}));

                    return true;
                }
            }

            return false;
        }

        pub fn trace(
            self: Self,
            comptime path: []const usize,
            target: usize,
            trail: *Trail,
        ) bool {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);
            const first = path ++ [_]usize{0};

            switch (comptime kindOf(Target)) {
                .component => {
                    if (!self.trace(first, target, trail)) return false;
                    if (comptime watched(path))
                        trail.push(self.entry(path, .component, .{}));

                    return true;
                },
                .dynamic => return self.trace(first, target, trail),
                .view => {},
                .list => return self.traceRows(path, target, trail),
                .select, .when => {
                    inline for (0..node.contents.len) |which| {
                        if (node.contents[which]) |content| {
                            const shown = self.shownAt(path, which, content);
                            if (shown.trace(&.{}, target, trail)) return true;
                        }
                    }

                    return false;
                },
            }

            const handler = comptime HandlerOf(Target);
            var found = false;

            // Views that take events through each other sit at one address,
            // so the ones inside are asked before this one answers.
            inline for (0..comptime ChildViews(Target).len) |index| {
                if (!found)
                    found = self.trace(path ++ [_]usize{index}, target, trail);
            }
            if (!found) found = handler != null and @intFromPtr(node) == target;
            if (!found) return false;

            if (handler) |Handler|
                trail.push(self.entry(path, .of(Handler.handles), .{}));

            return true;
        }

        pub fn stops(self: Self, comptime path: []const usize, found: *Stops) void {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);

            switch (comptime kindOf(Target)) {
                .component, .dynamic => self.stops(path ++ [_]usize{0}, found),
                .view => {
                    if (comptime takesFocus(Target) and !takesFocusInside(Target))
                        found.push(@intFromPtr(node));

                    inline for (0..comptime ChildViews(Target).len) |index|
                        self.stops(path ++ [_]usize{index}, found);
                },
                .list => self.stopsInRows(path, found),
                .select, .when => {
                    inline for (0..node.contents.len) |which| {
                        if (node.contents[which]) |content|
                            self.shownAt(path, which, content).stops(&.{}, found);
                    }
                },
            }
        }

        pub fn global(
            self: Self,
            comptime path: []const usize,
            press: input.KeyPress,
        ) bool {
            const Target = ViewAt(View, path);
            const node = nodeAt(View, &self.region.node, path);

            switch (comptime kindOf(Target)) {
                .component, .dynamic => {
                    return self.global(path ++ [_]usize{0}, press);
                },
                .view => {
                    if (comptime HandlerOf(Target)) |Handler| {
                        if (Handler.handles == .shortcut and Handler.keys.global and Handler.keys.matches(press)) {
                            if (self.receive(path, .{ .event = .shortcut })) return true;
                        }
                    }

                    inline for (0..comptime ChildViews(Target).len) |index|
                        if (self.global(path ++ [_]usize{index}, press)) return true;

                    return false;
                },
                .list => return self.globalInRows(path, press),
                .select, .when => {
                    inline for (0..node.contents.len) |which| {
                        if (node.contents[which]) |content| {
                            const shown = self.shownAt(path, which, content);
                            if (shown.global(&.{}, press)) return true;
                        }
                    }

                    return false;
                },
            }
        }

        pub fn tellSizes(self: Self, comptime path: []const usize) bool {
            const Target = ViewAt(View, path);
            if (comptime !watchesSize(Target)) return false;

            const node = nodeAt(View, &self.region.node, path);
            var told = false;

            switch (comptime kindOf(Target)) {
                .component, .dynamic => return self.tellSizes(path ++ [_]usize{0}),
                .view => {
                    if (comptime HandlerOf(Target)) |Handler| {
                        if (comptime Handler.handles == .size) told = self.tellSize(path);
                    }

                    inline for (0..comptime ChildViews(Target).len) |index|
                        told = self.tellSizes(path ++ [_]usize{index}) or told;
                },
                .list => for (node.rows.items) |held| {
                    told = self.row(path, held.region).tellSizes(&.{}) or told;
                },
                .select, .when => {
                    inline for (0..node.contents.len) |which| {
                        if (node.contents[which]) |content|
                            told = self.shownAt(path, which, content).tellSizes(&.{}) or told;
                    }
                },
            }

            return told;
        }

        fn tellSize(self: Self, comptime path: []const usize) bool {
            const node = nodeAt(View, &self.region.node, path);
            const size = layout.boxOf(node).size;
            if (node.told) |told|
                if (told.eql(size)) return false;

            node.told = size;
            self.rt.in_handler = true;
            defer self.rt.in_handler = false;

            _ = self.receive(path, .{ .event = .{ .size = size } });

            return true;
        }

        fn hitRows(
            self: Self,
            comptime path: []const usize,
            point: Point,
            origin: Point,
            trail: *Trail,
        ) bool {
            const node = nodeAt(View, &self.region.node, path);
            const local = point.minus(node.box.at);
            const at = origin.plus(node.box.at);
            var inside = false;

            for (node.rows.items) |held| {
                if (trail.covered) break;

                const shown = self.row(path, held.region);
                inside = shown.hit(&.{}, local, at, trail) or inside;
            }

            return inside;
        }

        fn traceRows(
            self: Self,
            comptime path: []const usize,
            target: usize,
            trail: *Trail,
        ) bool {
            const node = nodeAt(View, &self.region.node, path);

            for (node.rows.items) |held| {
                const shown = self.row(path, held.region);
                if (shown.trace(&.{}, target, trail)) return true;
            }

            return false;
        }

        fn stopsInRows(self: Self, comptime path: []const usize, found: *Stops) void {
            const node = nodeAt(View, &self.region.node, path);

            for (node.rows.items) |held|
                self.row(path, held.region).stops(&.{}, found);
        }

        fn globalInRows(
            self: Self,
            comptime path: []const usize,
            press: input.KeyPress,
        ) bool {
            const node = nodeAt(View, &self.region.node, path);

            for (node.rows.items) |held| {
                const shown = self.row(path, held.region);
                if (shown.global(&.{}, press)) return true;
            }

            return false;
        }
    };
}

pub fn Tree(Root: type) type {
    return struct {
        rt: *Runtime,
        region: *Region(Root),

        const Self = @This();
        const Top = Site(Root, void, 0);

        pub fn create(
            rt: *Runtime,
            seed: Root,
        ) std.mem.Allocator.Error!Self {
            const region = try Top.create(rt, .{}, seed);
            rt.events.probe = .{
                .root = region,
                .hit = hit,
                .trace = trace,
                .stops = stops,
                .global = global,
            };

            return .{
                .rt = rt,
                .region = region,
            };
        }

        pub fn destroy(self: Self) void {
            self.rt.events.probe = null;
            self.top().destroy();
        }

        fn top(self: Self) Top {
            return .{
                .region = self.region,
                .rt = self.rt,
            };
        }

        fn topOf(raw: *anyopaque, rt: *Runtime) Top {
            return .{
                .region = @ptrCast(@alignCast(raw)),
                .rt = rt,
            };
        }

        fn hit(raw: *anyopaque, rt: *Runtime, at: Point, trail: *Trail) void {
            const all = topOf(raw, rt);
            if (all.hitFloats(&.{}, at, trail)) return;

            _ = all.hit(&.{}, at, .{}, trail);
        }

        fn trace(raw: *anyopaque, rt: *Runtime, target: usize, trail: *Trail) void {
            _ = topOf(raw, rt).trace(&.{}, target, trail);
        }

        fn stops(raw: *anyopaque, rt: *Runtime, found: *Stops) void {
            topOf(raw, rt).stops(&.{}, found);
        }

        fn global(raw: *anyopaque, rt: *Runtime, press: input.KeyPress) bool {
            return topOf(raw, rt).global(&.{}, press);
        }

        pub fn state(self: Self) *Root {
            return &self.region.node.state;
        }

        pub fn change(self: Self, comptime func: anytype, args: anytype) void {
            _ = @call(.auto, func, .{self.state()} ++ args);
            // The state of a component is owned for the views inside it.
            self.top().mark(comptime Top.refFor(Root, &.{0}));
        }

        pub fn update(self: Self, size: geometry.Extent) bool {
            const rt = self.rt;
            rt.tasks.drain(rt);

            if (!size.eql(rt.window)) {
                rt.window = size;
                rt.wants_layout = true;
                rt.wants_frame = true;

                // An overlay is measured against the window, whatever space
                // the views around it have.
                if (comptime layout.mayFloat(NodeOf(Root))) rt.generation +%= 1;
            }

            self.top().process();

            if (rt.wants_layout or rt.wants_hover) {
                self.arrange(size);
                rt.wants_hover = false;
                rt.events.refreshHover(.still);

                // A handler for the hover may have changed state.
                self.top().process();
            }

            if (rt.events.wanted != null) {
                rt.events.focusWanted();
                self.top().process();
            }

            const draw = rt.wants_frame;
            rt.wants_frame = rt.wants_layout or self.top().isMoving();

            return draw;
        }

        // A handler that hears of a size may change what the size depends on, so the
        // rounds are limited.
        fn arrange(self: Self, size: geometry.Extent) void {
            for (0..4) |_| {
                if (!self.rt.wants_layout) return;

                self.rt.wants_layout = false;
                _ = layout.measure(&self.region.node, self.rt, .tight(size));
                if (!self.top().tellSizes(&.{})) return;

                self.top().process();
            }
        }

        pub fn paint(self: Self, painter: *layout.Painter) void {
            layout.paint(&self.region.node, painter, .{});
            painter.finish();
        }
    };
}
