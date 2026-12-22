const std = @import("std");

const ui = @import("root.zig");
const Runtime = ui.runtime.Runtime;

fn Root(View: type) type {
    return ui.tree.Site(View, void, 0);
}

fn measured(site: anytype, width: f32, height: f32) void {
    _ = ui.layout.measure(&site.region.node, site.rt, .tight(.{
        .width = width,
        .height = height,
    }));
}

const Counter = struct {
    count: f32 = 0,

    pub const view = ui.row(.{
        ui.shape(.rectangle)
            .frame(widthOf),
        ui.shape(.rectangle)
            .flex(1),
    });

    fn widthOf(self: *const Counter) ui.modifiers.FrameSize {
        return .{ .width = self.count };
    }
};

test "a binding writes the value of a function into its node" {
    var rt: Runtime = .init(std.testing.allocator);
    defer rt.deinit();

    const Site = Root(Counter);
    const region = try Site.create(&rt, .{}, .{ .count = 30 });
    const site: Site = .{
        .region = region,
        .rt = &rt,
    };
    defer site.destroy();

    measured(site, 100, 20);
    const flexed = &region.node.children[0].children[1];
    try std.testing.expectEqual(@as(f32, 70), ui.layout.boxOf(flexed).size.width);

    region.node.state.count = 60;
    region.header.mark(&Site.masks.owner[0]);
    site.process();
    measured(site, 100, 20);

    try std.testing.expectEqual(@as(f32, 40), ui.layout.boxOf(flexed).size.width);
    try std.testing.expectEqual(@as(f32, 60), ui.layout.boxOf(flexed).at.x);
}

fn Mounted(View: type) type {
    return struct {
        rt: *Runtime,
        site: Root(View),

        const Self = @This();

        fn init(seed: View) !Self {
            const rt = try std.testing.allocator.create(Runtime);
            rt.* = .init(std.testing.allocator);

            return .{
                .rt = rt,
                .site = .{
                    .region = try Root(View).create(rt, .{}, seed),
                    .rt = rt,
                },
            };
        }

        fn deinit(self: Self) void {
            self.site.destroy();
            self.rt.deinit();
            std.testing.allocator.destroy(self.rt);
        }

        fn frame(self: Self, width: f32, height: f32) void {
            self.site.process();
            measured(self.site, width, height);
        }

        fn changed(self: Self) void {
            self.site.region.header.mark(&Root(View).masks.owner[0]);
        }
    };
}

const Menu = struct {
    open: bool = false,
    tall: bool = false,

    pub const view = ui.column(.{
        ui.shape(.rectangle)
            .frame(.{ .height = 10 }),
        ui.when(isOpen, ui.shape(.rectangle)
            .frame(heightOf)),
    });

    fn isOpen(self: *const Menu) bool {
        return self.open;
    }

    fn heightOf(self: *const Menu) ui.modifiers.FrameSize {
        return .{ .height = if (self.tall) 50 else 20 };
    }
};

test "a when builds its content and passes changes on to it" {
    const mounted: Mounted(Menu) = try .init(.{});
    defer mounted.deinit();

    const menu = &mounted.site.region.node.state;
    const column = &mounted.site.region.node.children[0];
    mounted.frame(100, 100);
    try std.testing.expectEqual(@as(?usize, null), column.children[1].shown);

    menu.open = true;
    mounted.changed();
    mounted.frame(100, 100);
    const content = column.children[1].contents[0].?;
    try std.testing.expectEqual(@as(f32, 20), ui.layout.boxOf(&content.node).size.height);

    menu.tall = true;
    mounted.changed();
    mounted.frame(100, 100);
    try std.testing.expectEqual(@as(f32, 50), ui.layout.boxOf(&content.node).size.height);

    menu.open = false;
    mounted.changed();
    mounted.frame(100, 100);
    try std.testing.expectEqual(@as(?usize, null), column.children[1].shown);
}

const Theme = struct {
    wide: bool = false,
};

const Badge: type = struct {
    pub const view = ui.shape(.rectangle)
        .frame(sizeOf);

    fn sizeOf(theme: ui.Reads(.{Theme})) ui.modifiers.FrameSize {
        return .{ .width = if (theme.get(Theme).wide) 80 else 8 };
    }
};

test "state is declared in the parameters" {
    comptime {
        const use = ui.tree.planOf(Badge);
        std.debug.assert(use.Free.len == 1);
        std.debug.assert(use.Free[0] == Theme);
    }
}

const Shell = struct {
    wide: bool = false,

    pub const view = ui.row(.{
        partOf,
        ui.shape(.rectangle)
            .flex(1),
    });

    fn partOf(self: *const Shell) @TypeOf(part(0)) {
        return part(if (self.wide) 60 else 10);
    }

    fn part(width: f32) @TypeOf(ui.shape(.rectangle).frame(.{})) {
        return ui.shape(.rectangle)
            .frame(.{ .width = width });
    }
};

test "a view function writes its view into the nodes it made" {
    const mounted: Mounted(Shell) = try .init(.{});
    defer mounted.deinit();

    const row = &mounted.site.region.node.children[0];
    mounted.frame(100, 10);
    try std.testing.expectEqual(@as(f32, 90), ui.layout.boxOf(&row.children[1]).size.width);

    mounted.site.region.node.state.wide = true;
    mounted.changed();
    mounted.frame(100, 10);
    try std.testing.expectEqual(@as(f32, 40), ui.layout.boxOf(&row.children[1]).size.width);
}

const Slider = struct {
    far: bool = false,

    pub const view = ui.row(.{
        ui.shape(.rectangle)
            .frame(ui.animate(sizeOf, ui.tween(.{
            .duration = 1,
            .curve = .linear,
        }))),
    });

    fn sizeOf(self: *const Slider) ui.modifiers.FrameSize {
        return .{ .width = if (self.far) 100 else 0 };
    }
};

test "an animated value moves until it arrives" {
    const mounted: Mounted(Slider) = try .init(.{});
    defer mounted.deinit();

    const frame = &mounted.site.region.node.children[0].children[0];
    mounted.frame(200, 10);
    try std.testing.expectEqual(@as(f32, 0), frame.box.size.width);

    mounted.site.region.node.state.far = true;
    mounted.changed();
    mounted.frame(200, 10);
    try std.testing.expect(mounted.site.isMoving());

    mounted.rt.now = 0.5;
    mounted.frame(200, 10);
    try std.testing.expectApproxEqAbs(@as(f32, 50), frame.box.size.width, 0.01);

    mounted.rt.now = 2;
    mounted.frame(200, 10);
    try std.testing.expectEqual(@as(f32, 100), frame.box.size.width);
    try std.testing.expect(!mounted.site.isMoving());
}

test "a node that keeps its size leaves the nodes around it alone" {
    const mounted: Mounted(Counter) = try .init(.{ .count = 30 });
    defer mounted.deinit();

    mounted.frame(100, 20);
    const row = &mounted.site.region.node.children[0];
    const fixed = &row.children[0];

    ui.layout.invalidate(&fixed.children[0].box);
    try std.testing.expect(row.box.below);
    try std.testing.expect(!row.box.dirty);

    row.box.at.x = 7;
    measured(mounted.site, 100, 20);
    try std.testing.expect(!row.box.below);
    try std.testing.expectEqual(@as(f32, 7), row.box.at.x);
}

fn heading(view: anytype) @TypeOf(view) {
    return view
        .size(24)
        .weight(600);
}

const Label = struct {
    count: i32 = 0,
    urgent: bool = false,

    pub const view = ui.column(.{
        ui.text(labelOf)
            .size(20)
            .weight(.bold)
            .color(colorOf),
        ui.text("fixed")
            .apply(heading),
        titleOf,
    });

    fn labelOf(self: *const Label, cx: ui.Context) []const u8 {
        return cx.print("count {d}", .{self.count});
    }

    fn colorOf(self: *const Label) ui.gfx.Color {
        return if (self.urgent) .white else .black;
    }

    fn titleOf(self: *const Label) ui.Text {
        return ui.text(if (self.urgent) "now" else "later");
    }
};

test "text takes its content from a function and keeps a copy" {
    const mounted: Mounted(Label) = try .init(.{ .count = 3 });
    defer mounted.deinit();

    const column = &mounted.site.region.node.children[0];
    mounted.frame(100, 100);
    try std.testing.expectEqualStrings("count 3", column.children[0].values.content);
    try std.testing.expectEqual(@as(f32, 700), column.children[0].values.weight.value);
    try std.testing.expectEqual(@as(f32, 600), column.children[1].values.weight.value);
    try std.testing.expectEqualStrings("later", column.children[2].children[0].values.content);

    mounted.site.region.node.state.count = 12;
    mounted.site.region.node.state.urgent = true;
    mounted.changed();
    mounted.frame(100, 100);
    try std.testing.expectEqualStrings("count 12", column.children[0].values.content);
    try std.testing.expectEqualStrings("now", column.children[2].children[0].values.content);
    try std.testing.expectEqual(ui.gfx.Color.white, column.children[0].values.color);
}

const Button = struct {
    taps: u32 = 0,
    hovers: u32 = 0,

    pub const view = ui.shape(.rectangle)
        .fill(fillOf)
        .frame(.{
            .width = 40,
            .height = 20,
        })
        .onTap(tapped)
        .onHover(hovered);

    fn tapped(self: *Button, _: ui.input.Tap) void {
        self.taps += 1;
    }

    fn hovered(self: *Button, hover: ui.input.Hover) void {
        if (hover.phase == .enter) self.hovers += 1;
    }

    fn fillOf(touch: ui.Reads(.{ui.Interaction})) ui.gfx.Color {
        const interaction = touch.get(ui.Interaction);
        if (interaction.pressed) return .white;

        return if (interaction.focus_visible) .transparent else .black;
    }
};

const Toolbar = struct {
    saved: u32 = 0,
    confirmed: u32 = 0,

    pub const view = ui.row(.{
        Button{},
        Button{},
    })
        .onShortcut(.{
            .global,
            .ctrl,
            .s,
        }, save)
        .onShortcut(.{
        .global,
        .enter,
    }, confirm);

    fn save(self: *Toolbar) void {
        self.saved += 1;
    }

    fn confirm(self: *Toolbar) void {
        self.confirmed += 1;
    }
};

const Gauge = struct {
    level: f32 = 10,

    pub const view = ui.shape(.rectangle)
        .frame(sizeOf);

    fn sizeOf(self: *const Gauge) ui.modifiers.FrameSize {
        return .{
            .width = self.level,
            .height = 10,
        };
    }

    fn raise(self: *Gauge, level: f32) void {
        self.level = level;
    }
};

test "a change from outside the views lays the root out again" {
    const rt = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(rt);
    rt.* = .init(std.testing.allocator);
    defer rt.deinit();

    const tree: ui.tree.Tree(Gauge) = try .create(rt, .{});
    defer tree.destroy();

    const size: ui.Extent = .{
        .width = 200,
        .height = 20,
    };
    _ = tree.update(size);
    try std.testing.expect(!tree.update(size));

    tree.change(Gauge.raise, .{40});
    try std.testing.expect(tree.update(size));
    try std.testing.expectEqual(@as(?f32, 40), tree.region.node.children[0].values.frame.width);
}

test "events reach the handlers and the interaction of a component" {
    const rt = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(rt);
    rt.* = .init(std.testing.allocator);
    defer rt.deinit();

    const tree: ui.tree.Tree(Toolbar) = try .create(rt, .{});
    defer tree.destroy();

    const size: ui.Extent = .{
        .width = 200,
        .height = 20,
    };
    _ = tree.update(size);

    const row = &tree.region.node.children[0].children[0].children[0];
    const first = &row.children[0];
    const second = &row.children[1];
    const fill = &second.children[0].children[0].children[0].children[0].values.fill;

    rt.events.pointerMoved(.{
        .x = 50,
        .y = 10,
    });
    try std.testing.expectEqual(@as(u32, 1), second.state.hovers);
    try std.testing.expectEqual(@as(u32, 0), first.state.hovers);
    try std.testing.expect(second.interaction.hovered);

    rt.events.button(.{
        .phase = .down,
        .at = .{
            .x = 50,
            .y = 10,
        },
    });
    _ = tree.update(size);
    try std.testing.expect(second.interaction.pressed);
    try std.testing.expectEqual(ui.gfx.Color.white, fill.*);

    rt.events.button(.{
        .phase = .up,
        .at = .{
            .x = 50,
            .y = 10,
        },
    });
    _ = tree.update(size);
    try std.testing.expectEqual(@as(u32, 1), second.state.taps);
    try std.testing.expectEqual(ui.gfx.Color.black, fill.*);

    rt.events.key(.{ .key = .tab });
    _ = tree.update(size);
    try std.testing.expect(first.interaction.focus_visible);

    rt.events.key(.{ .key = .enter });
    try std.testing.expectEqual(@as(u32, 1), first.state.taps);
    try std.testing.expectEqual(@as(u32, 0), tree.state().confirmed);

    rt.events.key(.{
        .key = .s,
        .modifiers = .{ .ctrl = true },
    });
    try std.testing.expectEqual(@as(u32, 1), tree.state().saved);

    rt.events.key(.{ .key = .escape });
    try std.testing.expect(!first.interaction.focused);

    rt.events.key(.{ .key = .enter });
    try std.testing.expectEqual(@as(u32, 1), tree.state().confirmed);
}

const Tint = struct {
    width: f32,
};

const Swatch: type = struct {
    pub const view = ui.shape(.rectangle)
        .frame(sizeOf);

    fn sizeOf(tint: ui.Reads(.{Tint})) ui.modifiers.FrameSize {
        return .{ .width = tint.get(Tint).width };
    }
};

const Palette = struct {
    wide: bool = false,
    open: bool = false,

    pub const view = ui.provide(tintOf, ui.row(.{
        Swatch{},
        ui.when(isOpen, Swatch{}),
        ui.provide(halved, Swatch{}),
    }));

    fn tintOf(self: *const Palette) Tint {
        return .{ .width = if (self.wide) 40 else 20 };
    }

    fn halved(tint: ui.Reads(.{Tint})) Tint {
        return .{ .width = tint.get(Tint).width / 2 };
    }

    fn isOpen(self: *const Palette) bool {
        return self.open;
    }
};

test "provided state reaches the views inside and follows its function" {
    const mounted: Mounted(Palette) = try .init(.{ .open = true });
    defer mounted.deinit();

    const row = &mounted.site.region.node.children[0].children[0];
    const shown = &row.children[1].contents[0].?.node;
    mounted.frame(200, 10);
    try std.testing.expectEqual(@as(f32, 20), ui.layout.boxOf(&row.children[0]).size.width);
    try std.testing.expectEqual(@as(f32, 20), ui.layout.boxOf(shown).size.width);
    try std.testing.expectEqual(@as(f32, 10), ui.layout.boxOf(&row.children[2]).size.width);

    mounted.site.region.node.state.wide = true;
    mounted.changed();
    mounted.frame(200, 10);
    try std.testing.expectEqual(@as(f32, 40), ui.layout.boxOf(&row.children[0]).size.width);
    try std.testing.expectEqual(@as(f32, 40), ui.layout.boxOf(shown).size.width);
    try std.testing.expectEqual(@as(f32, 20), ui.layout.boxOf(&row.children[2]).size.width);
}

const Key = struct {
    taps: u32 = 0,

    pub const view = ui.provide(tintOf, ui.shape(.rectangle)
        .frame(sizeOf)
        .onTap(tapped));

    fn tintOf() Tint {
        return .{ .width = 30 };
    }

    fn sizeOf(read: ui.Reads(.{
        Tint,
        ui.Interaction,
    })) ui.modifiers.FrameSize {
        return .{ .width = read.get(Tint).width + @as(f32, if (read.get(ui.Interaction).pressed) 1 else 0) };
    }

    fn tapped(self: *Key) void {
        self.taps += 1;
    }
};

test "a provide leaves the interaction to the component around it" {
    const rt = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(rt);
    rt.* = .init(std.testing.allocator);
    defer rt.deinit();

    const tree: ui.tree.Tree(Key) = try .create(rt, .{});
    defer tree.destroy();

    const size: ui.Extent = .{
        .width = 30,
        .height = 10,
    };
    _ = tree.update(size);
    const frame = &tree.region.node.children[0].children[0].children[0];
    try std.testing.expectEqual(@as(?f32, 30), frame.values.frame.width);

    rt.events.button(.{
        .phase = .down,
        .at = .{
            .x = 5,
            .y = 5,
        },
    });
    _ = tree.update(size);
    try std.testing.expectEqual(@as(?f32, 31), frame.values.frame.width);
}

const Todo = struct {
    id: u32,
    wide: bool = false,
};

const Entry = struct {
    id: u32,
    taps: u32 = 0,

    pub const view = ui.shape(.rectangle)
        .frame(sizeOf)
        .onTap(tapped);

    fn sizeOf(self: *const Entry, todos: ui.Reads(.{Todos})) ui.modifiers.FrameSize {
        for (todos.get(Todos).items) |todo| {
            if (todo.id != self.id) continue;

            return .{
                .width = if (todo.wide) 80 else 40,
                .height = 10,
            };
        }

        return .{};
    }

    fn tapped(self: *Entry, _: ui.input.Tap) void {
        self.taps += 1;
    }
};

const Todos = struct {
    items: []const Todo = &.{},

    pub const view = ui.column(.{
        ui.list(itemsOf, entryOf)
            .key(idOf)
            .gap(2),
    });

    fn itemsOf(self: *const Todos) []const Todo {
        return self.items;
    }

    fn entryOf(todo: Todo) Entry {
        return .{ .id = todo.id };
    }

    fn idOf(todo: Todo) u32 {
        return todo.id;
    }
};

test "the rows of a list follow their elements" {
    const mounted: Mounted(Todos) = try .init(.{ .items = &.{
        .{ .id = 1 },
        .{ .id = 2 },
    } });
    defer mounted.deinit();

    const todos = &mounted.site.region.node.state;
    const list = &mounted.site.region.node.children[0].children[0];
    mounted.frame(100, 100);
    try std.testing.expectEqual(@as(usize, 2), list.rows.items.len);
    try std.testing.expectEqual(@as(f32, 22), list.box.size.height);

    const first = list.rows.items[0].region;
    first.node.children[0].state.taps = 7;

    todos.items = &.{
        .{ .id = 3 },
        .{
            .id = 1,
            .wide = true,
        },
    };
    mounted.changed();
    mounted.frame(100, 100);

    try std.testing.expectEqual(@as(usize, 2), list.rows.items.len);
    try std.testing.expectEqual(first, list.rows.items[1].region);
    try std.testing.expectEqual(@as(u32, 7), first.node.children[0].state.taps);
    try std.testing.expectEqual(@as(f32, 80), ui.layout.boxOf(&first.node).size.width);
    try std.testing.expectEqual(@as(f32, 12), ui.layout.boxOf(&first.node).at.y);

    todos.items = &.{};
    mounted.changed();
    mounted.frame(100, 100);
    try std.testing.expectEqual(@as(usize, 0), list.rows.items.len);
}

const Tiles = struct {
    items: []const Todo = &.{},

    pub const view = ui.list(itemsOf, tileOf)
        .tile(40)
        .gap(10);

    fn itemsOf(self: *const Tiles) []const Todo {
        return self.items;
    }

    fn tileOf(todo: Todo) @TypeOf(ui.shape(.rectangle).frame(.{ .height = @as(f32, 0) })) {
        const height: f32 = if (todo.wide) 30 else 10;

        return ui.shape(.rectangle)
            .frame(.{ .height = height });
    }
};

test "the tiles of a list share the width of a line" {
    const mounted: Mounted(Tiles) = try .init(.{ .items = &.{
        .{ .id = 1 },
        .{
            .id = 2,
            .wide = true,
        },
        .{ .id = 3 },
    } });
    defer mounted.deinit();

    const list = &mounted.site.region.node.children[0];
    mounted.frame(110, 100);

    const first = ui.layout.boxOf(&list.rows.items[0].region.node);
    const second = ui.layout.boxOf(&list.rows.items[1].region.node);
    const third = ui.layout.boxOf(&list.rows.items[2].region.node);
    try std.testing.expectEqual(@as(f32, 50), first.size.width);
    try std.testing.expectEqual(@as(f32, 60), second.at.x);
    try std.testing.expectEqual(@as(f32, 0), second.at.y);
    try std.testing.expectEqual(@as(f32, 0), third.at.x);
    try std.testing.expectEqual(@as(f32, 40), third.at.y);

    mounted.frame(30, 100);
    try std.testing.expectEqual(@as(f32, 30), first.size.width);
    try std.testing.expectEqual(@as(f32, 20), second.at.y);
}

const Popup = struct {
    open: bool = false,
    picked: u32 = 0,
    behind: u32 = 0,

    pub const view = ui.column(.{
        ui.shape(.rectangle)
            .frame(.{
                .width = 60,
                .height = 20,
            })
            .onTap(toggle),
        ui.when(isOpen, ui.overlay(.bottom_left, ui.shape(.rectangle)
            .frame(.{
                .width = 100,
                .height = 50,
            })
            .onTap(pick))),
        ui.shape(.rectangle)
            .frame(.{
                .width = 200,
                .height = 100,
            })
            .onTap(missed),
    });

    fn isOpen(self: *const Popup) bool {
        return self.open;
    }

    fn toggle(self: *Popup, _: ui.input.Tap) void {
        self.open = !self.open;
    }

    fn pick(self: *Popup, _: ui.input.Tap) void {
        self.picked += 1;
    }

    fn missed(self: *Popup, _: ui.input.Tap) void {
        self.behind += 1;
    }
};

fn click(rt: *Runtime, x: f32, y: f32) void {
    const at: ui.Point = .{
        .x = x,
        .y = y,
    };
    rt.events.button(.{
        .phase = .down,
        .at = at,
    });
    rt.events.button(.{
        .phase = .up,
        .at = at,
    });
}

const Knob = struct {
    from: ?f32 = null,
    moved: f32 = 0,
    taps: u32 = 0,
    let_go: bool = false,

    pub const view = ui.shape(.rectangle)
        .onTap(tapped)
        .onPointer(drag);

    fn tapped(self: *Knob) void {
        self.taps += 1;
    }

    fn drag(self: *Knob, pointer: ui.input.Pointer) bool {
        switch (pointer.phase) {
            .down => self.from = pointer.at.x,
            .move => {
                if (!pointer.down or @abs(pointer.at.x - self.from.?) < 4) return false;

                self.moved = pointer.at.x - self.from.?;

                return true;
            },
            .cancel, .up => self.let_go = true,
        }

        return false;
    }
};

test "a view that takes a move while a button is down holds the pointer" {
    const rt = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(rt);
    rt.* = .init(std.testing.allocator);
    defer rt.deinit();

    const tree: ui.tree.Tree(Knob) = try .create(rt, .{});
    defer tree.destroy();

    _ = tree.update(.{
        .width = 100,
        .height = 20,
    });
    const knob = tree.state();
    click(rt, 10, 10);
    try std.testing.expectEqual(1, knob.taps);

    rt.events.pointerMoved(.{
        .x = 50,
        .y = 10,
    });
    try std.testing.expectEqual(0, knob.moved);

    rt.events.button(.{
        .phase = .down,
        .at = .{
            .x = 50,
            .y = 10,
        },
    });
    rt.events.pointerMoved(.{
        .x = 60,
        .y = 10,
    });
    rt.events.pointerMoved(.{
        .x = 400,
        .y = 10,
    });
    try std.testing.expectEqual(350, knob.moved);

    rt.events.button(.{
        .phase = .up,
        .at = .{
            .x = 60,
            .y = 10,
        },
    });
    try std.testing.expect(knob.let_go);
    try std.testing.expectEqual(1, knob.taps);
}

const Parcel = struct {
    outside: bool = false,
    began: bool = false,
    moves: u32 = 0,
    releases: u32 = 0,
    cancels: u32 = 0,

    pub const view = ui.shape(.rectangle)
        .onPointer(carry);

    fn carry(self: *Parcel, pointer: ui.input.Pointer, cx: ui.Context) bool {
        switch (pointer.phase) {
            .down => {},
            .move => {
                self.moves += 1;
                self.outside = pointer.outside;
                if (pointer.outside) self.began = cx.drag(.{ .files = &.{"/tmp/parcel"} });
            },
            .up => self.releases += 1,
            .cancel => self.cancels += 1,
        }

        return true;
    }
};

test "a drag out of the window cancels the press that began it" {
    const rt = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(rt);
    rt.* = .init(std.testing.allocator);
    defer rt.deinit();

    const tree: ui.tree.Tree(Parcel) = try .create(rt, .{});
    defer tree.destroy();
    _ = tree.update(.{
        .width = 100,
        .height = 20,
    });
    const parcel = tree.state();
    const inside: ui.Point = .{
        .x = 10,
        .y = 10,
    };
    const beyond: ui.Point = .{
        .x = 100,
        .y = 10,
    };

    try std.testing.expect(!rt.drag(.{ .files = &.{"/tmp/parcel"} }));

    rt.events.button(.{
        .phase = .down,
        .at = inside,
    });
    rt.events.pointerMoved(.{
        .x = 99,
        .y = 10,
    });
    try std.testing.expect(!parcel.outside);
    try std.testing.expectEqual(0, parcel.cancels);

    rt.events.pointerMoved(beyond);
    try std.testing.expect(parcel.outside);
    try std.testing.expect(parcel.began);
    try std.testing.expectEqual(1, parcel.cancels);
    try std.testing.expectEqual(1, rt.dragged.items.len);
    try std.testing.expectEqualStrings("/tmp/parcel", rt.dragged.items[0]);

    const moves = parcel.moves;
    rt.events.pointerMoved(beyond);
    rt.events.button(.{
        .phase = .up,
        .at = beyond,
    });
    try std.testing.expectEqual(moves, parcel.moves);
    try std.testing.expectEqual(0, parcel.releases);

    rt.events.button(.{
        .phase = .down,
        .at = inside,
    });
    rt.events.button(.{
        .phase = .up,
        .at = inside,
    });
    try std.testing.expectEqual(1, parcel.releases);
}

test "an overlay takes no place and keeps the pointer from what is behind" {
    const rt = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(rt);
    rt.* = .init(std.testing.allocator);
    defer rt.deinit();

    const tree: ui.tree.Tree(Popup) = try .create(rt, .{});
    defer tree.destroy();

    const size: ui.Extent = .{
        .width = 300,
        .height = 200,
    };
    _ = tree.update(size);

    click(rt, 10, 10);
    _ = tree.update(size);
    try std.testing.expect(tree.state().open);

    const column = &tree.region.node.children[0];
    const content = column.children[1].contents[0].?;
    try std.testing.expectEqual(@as(f32, 20), ui.layout.boxOf(&column.children[2]).at.y);

    // Painting places the overlay, and a canvas is not needed for that.
    content.node.shown_at = .{
        .x = 0,
        .y = 20,
    };

    click(rt, 50, 40);
    try std.testing.expectEqual(@as(u32, 1), tree.state().picked);
    try std.testing.expectEqual(@as(u32, 0), tree.state().behind);

    click(rt, 150, 40);
    try std.testing.expectEqual(@as(u32, 1), tree.state().behind);
}

const Pane = struct {
    width: f32 = 0,
    open: bool = true,
    behind: u32 = 0,
    covered: bool = true,

    pub const view = ui.stack(.{
        ui.shape(.rectangle)
            .onTap(missed),
        ui.when(isOpen, ui.shape(.rectangle)
            .frame(sizeOf)
            .cover(isCovered))
            .linger(1),
    })
        .alignment(.left)
        .onSize(resized);

    fn resized(self: *Pane, size: ui.Extent) void {
        self.width = size.width;
    }

    fn sizeOf(self: *const Pane) ui.modifiers.FrameSize {
        return .{ .width = self.width / 2 };
    }

    fn isCovered(self: *const Pane) bool {
        return self.covered;
    }

    fn isOpen(self: *const Pane) bool {
        return self.open;
    }

    fn missed(self: *Pane) void {
        self.behind += 1;
    }
};

const Window = struct {
    rt: *Runtime,
    tree: ui.tree.Tree(Pane),

    const size: ui.Extent = .{
        .width = 200,
        .height = 100,
    };

    fn init(pane: Pane) !Window {
        const rt = try std.testing.allocator.create(Runtime);
        rt.* = .init(std.testing.allocator);
        const tree: ui.tree.Tree(Pane) = try .create(rt, pane);
        _ = tree.update(size);

        return .{
            .rt = rt,
            .tree = tree,
        };
    }

    fn deinit(self: Window) void {
        self.tree.destroy();
        self.rt.deinit();
        std.testing.allocator.destroy(self.rt);
    }

    fn change(self: Window) void {
        self.tree.region.header.mark(&Root(Pane).masks.owner[0]);
        _ = self.tree.update(size);
    }

    fn stack(self: Window) @TypeOf(&self.tree.region.node.children[0].children[0]) {
        return &self.tree.region.node.children[0].children[0];
    }
};

test "the layout follows what a handler of a size changes in the same frame" {
    const window: Window = try .init(.{});
    defer window.deinit();

    const pane = &window.stack().children[1].contents[0].?.node;
    try std.testing.expectEqual(@as(f32, 100), ui.layout.boxOf(pane).size.width);

    _ = window.tree.update(.{
        .width = 60,
        .height = 100,
    });
    try std.testing.expectEqual(@as(f32, 30), ui.layout.boxOf(pane).size.width);
}

test "a view that covers keeps the pointer from what is behind" {
    const window: Window = try .init(.{});
    defer window.deinit();

    click(window.rt, 10, 50);
    try std.testing.expectEqual(@as(u32, 0), window.tree.state().behind);

    click(window.rt, 150, 50);
    try std.testing.expectEqual(@as(u32, 1), window.tree.state().behind);

    window.tree.state().covered = false;
    window.change();
    click(window.rt, 10, 50);
    try std.testing.expectEqual(@as(u32, 2), window.tree.state().behind);
}

test "the content of a when on its way out lets the pointer through" {
    const window: Window = try .init(.{});
    defer window.deinit();

    window.tree.state().open = false;
    window.change();
    click(window.rt, 10, 50);
    try std.testing.expectEqual(@as(u32, 1), window.tree.state().behind);
}

test "a when that lingers keeps its content for a while" {
    const window: Window = try .init(.{});
    defer window.deinit();

    const when = &window.stack().children[1];
    window.tree.state().open = false;
    window.change();
    try std.testing.expectEqual(@as(?usize, 0), when.shown);

    window.rt.now = 0.5;
    try std.testing.expect(window.tree.update(Window.size));
    try std.testing.expectEqual(@as(?usize, 0), when.shown);

    window.rt.now = 1;
    try std.testing.expect(window.tree.update(Window.size));
    try std.testing.expectEqual(@as(?usize, null), when.shown);
    _ = window.tree.update(Window.size);
    try std.testing.expect(!window.tree.update(Window.size));
}

const Loader = struct {
    loading: bool = false,
    total: u32 = 0,
    ticks: u32 = 0,
    feed: ?ui.Handle(Loader) = null,

    pub const view = ui.shape(.rectangle)
        .frame(.{
            .width = 10,
            .height = 10,
        })
        .onTap(load);

    fn load(self: *Loader, own: ui.Writes(.{Loader}), cx: ui.Context, _: ui.input.Tap) void {
        self.loading = true;
        self.feed = own.handle(Loader);
        cx.run(.{
            .action = sum,
            .args = .{
                @as(u32, 20),
                @as(u32, 22),
            },
            .then = store,
        });
    }

    fn sum(first: u32, second: u32) u32 {
        return first + second;
    }

    fn store(self: *Loader, total: u32) void {
        self.total = total;
        self.loading = false;
    }

    fn tick(self: *Loader, by: u32) void {
        self.ticks += by;
    }
};

test "work on another thread comes back to the UI thread" {
    const rt = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(rt);
    rt.* = .init(std.testing.allocator);
    defer rt.deinit();

    const tree: ui.tree.Tree(Loader) = try .create(rt, .{});
    defer tree.destroy();

    const size: ui.Extent = .{
        .width = 10,
        .height = 10,
    };
    _ = tree.update(size);
    click(rt, 5, 5);
    try std.testing.expect(tree.state().loading);

    const feed = tree.state().feed.?;
    defer feed.deinit();
    feed.run(Loader.tick, .{@as(u32, 3)});

    while (tree.state().loading) {
        _ = tree.update(size);
        try std.Thread.yield();
    }

    try std.testing.expectEqual(@as(u32, 42), tree.state().total);
    try std.testing.expectEqual(@as(u32, 3), tree.state().ticks);
}

const Asker = struct {
    keys: u32 = 0,
    spot: ui.Point = .{
        .x = 40,
        .y = 30,
    },

    pub const view = ui.column(.{
        ui.shape(.rectangle)
            .frame(.{
                .width = 60,
                .height = 20,
            })
            .onKey(typed)
            .onSize(arrived),
        ui.overlay(.top_left, ui.shape(.rectangle)
            .frame(.{
            .width = 10,
            .height = 10,
        }))
            .place(spotOf),
    });

    fn typed(self: *Asker, _: ui.input.KeyPress) void {
        self.keys += 1;
    }

    fn arrived(_: ui.Extent, cx: ui.Context) void {
        cx.focus();
    }

    fn spotOf(self: *const Asker) ui.Placement {
        return .at(self.spot.x, self.spot.y);
    }
};

test "a handler gives the focus to the view inside it, and an overlay follows a point" {
    const rt = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(rt);
    rt.* = .init(std.testing.allocator);
    defer rt.deinit();

    const tree: ui.tree.Tree(Asker) = try .create(rt, .{});
    defer tree.destroy();

    const size: ui.Extent = .{
        .width = 300,
        .height = 200,
    };
    _ = tree.update(size);

    rt.events.key(.{ .key = .a });
    try std.testing.expectEqual(@as(u32, 1), tree.state().keys);

    const overlay = &tree.region.node.children[0].children[1];
    try std.testing.expectEqual(ui.Placement.at(40, 30), overlay.values.placement);
}
