const builtin = @import("builtin");
const gfx = @import("gfx");
const std = @import("std");
const window = @import("window");

const geometry = @import("geometry.zig");
const input = @import("input.zig");
const layout = @import("layout.zig");
const Runtime = @import("runtime.zig").Runtime;
const scene_zig = @import("scene.zig");
const Tree = @import("tree.zig").Tree;

pub const Error = gfx.Error || window.Error || error{NoTextSystem};

fn seconds() f64 {
    switch (builtin.os.tag) {
        .linux => {
            var time: std.os.linux.timespec = undefined;
            _ = std.os.linux.clock_gettime(.MONOTONIC, &time);
            const whole: f64 = @floatFromInt(time.sec);
            const part: f64 = @floatFromInt(time.nsec);

            return whole + part / std.time.ns_per_s;
        },
        else => @compileError("no clock for this system yet"),
    }
}

fn modifiersOf(held: window.Modifiers) input.Modifiers {
    return .{
        .alt = held.alt,
        .ctrl = held.ctrl,
        .shift = held.shift,
        .super = held.super,
    };
}

fn keyOf(logical: window.LogicalKey) input.Key {
    return switch (logical) {
        .character => |character| .ofCharacter(character),
        .named => |named| switch (named) {
            .alt => .alt,
            .arrow_down => .arrow_down,
            .arrow_left => .arrow_left,
            .arrow_right => .arrow_right,
            .arrow_up => .arrow_up,
            .backspace => .backspace,
            .control => .ctrl,
            .delete => .delete,
            .end => .end,
            .enter => .enter,
            .escape => .escape,
            .f1 => .f1,
            .f10 => .f10,
            .f11 => .f11,
            .f12 => .f12,
            .f2 => .f2,
            .f3 => .f3,
            .f4 => .f4,
            .f5 => .f5,
            .f6 => .f6,
            .f7 => .f7,
            .f8 => .f8,
            .f9 => .f9,
            .home => .home,
            .insert => .insert,
            .meta => .super,
            .page_down => .page_down,
            .page_up => .page_up,
            .shift => .shift,
            .space => .space,
            .tab => .tab,
            .caps_lock, .unidentified => .other,
        },
    };
}

fn buttonOf(button: window.PointerButton) input.Button {
    return switch (button) {
        .back => .back,
        .forward => .forward,
        .left => .left,
        .middle => .middle,
        .other => .other,
        .right => .right,
    };
}

fn pointOf(at: window.Point) geometry.Point {
    return .{
        .x = @floatCast(at.x),
        .y = @floatCast(at.y),
    };
}

pub fn Host(Scene: type) type {
    comptime scene_zig.check(Scene);
    const Root: type = @FieldType(Scene, "root");

    return struct {
        allocator: std.mem.Allocator,
        background: gfx.Color,
        vsync: bool,
        transparent: bool,
        rt: Runtime,
        win: window.Window,
        tree: Tree(Root),
        canvas: ?gfx.Canvas = null,
        typing: bool = false,
        told: ?geometry.Bounds = null,
        failure: ?Error = null,
        started: f64,

        const Self = @This();

        // `texts` has to outlive the host.
        pub fn open(
            allocator: std.mem.Allocator,
            app: *window.App,
            texts: *gfx.TextSystem,
            scene: Scene,
        ) Error!*Self {
            const self = try allocator.create(Self);
            errdefer allocator.destroy(self);

            self.* = .{
                .allocator = allocator,
                .background = scene.background,
                .vsync = scene.vsync,
                .transparent = if (@hasField(Scene, "transparent")) scene.transparent else false,
                .rt = .init(allocator),
                .win = undefined,
                .tree = undefined,
                .started = seconds(),
            };
            const rt = &self.rt;
            errdefer rt.deinit();
            rt.texts = texts;
            for (scene.fonts) |path| try rt.addFont(path);

            self.win = try scene.open(app);
            errdefer self.win.close();
            rt.scale = @floatCast(self.win.metrics().scale);
            rt.waker = app.waker();
            rt.clipboard = .{
                .context = app,
                .write = copy,
                .read = paste,
            };
            rt.dragging = .{
                .context = self,
                .start = startDrag,
            };

            self.tree = try .create(rt, scene.root);
            self.win.requestFrame();

            return self;
        }

        pub fn close(self: *Self) void {
            self.tree.destroy();
            if (self.canvas) |*canvas| canvas.deinit();
            self.win.close();
            self.rt.deinit();
            self.allocator.destroy(self);
        }

        pub fn change(self: *Self, comptime func: anytype, args: anytype) void {
            self.tree.change(func, args);
            self.win.requestFrame();
        }

        pub fn onEvent(self: *Self, app: *window.App, event: window.Event) void {
            if (event.window()) |win|
                if (!win.eql(self.win)) return;

            const events = &self.rt.events;
            _ = self.rt.scratch.reset(.retain_capacity);

            switch (event) {
                .frame => |win| self.render(win) catch |err| {
                    self.failure = err;

                    return app.quit();
                },
                .metrics_changed => self.rt.wants_frame = true,
                .focus_changed => |changed| events.activate(changed.focused),
                .pointer_entered, .pointer_moved => |moved| {
                    events.pointerMoved(pointOf(moved.position));
                },
                .pointer_left => events.pointerMoved(null),
                .pointer_button => |pressed| events.button(.{
                    .phase = if (pressed.state == .pressed) .down else .up,
                    .button = buttonOf(pressed.button),
                    .at = pointOf(pressed.position),
                    .modifiers = modifiersOf(pressed.modifiers),
                    .time = seconds(),
                }),
                // The window counts a turn toward the user as positive.
                .pointer_wheel => |turned| events.wheel(.{
                    .x = @floatCast(turned.delta_x),
                    .y = @floatCast(-turned.delta_y),
                    .at = pointOf(turned.position),
                    .lines = turned.unit == .lines,
                    .modifiers = modifiersOf(turned.modifiers),
                }),
                .key => |pressed| {
                    events.key(.{
                        .key = keyOf(pressed.logical),
                        .character = switch (pressed.logical) {
                            .character => |character| character,
                            .named => null,
                        },
                        .modifiers = modifiersOf(pressed.modifiers),
                        .phase = switch (pressed.state) {
                            .pressed => .down,
                            .released => .up,
                            .repeated => .repeat,
                        },
                    });
                },
                .text_committed => |typed| events.text(.{ .text = typed.text }),
                .text_preedit => |typed| events.text(.{
                    .text = typed.text,
                    .composing = true,
                    .cursor = if (typed.cursor) |cursor|
                        .{
                            .start = cursor.begin,
                            .end = cursor.end,
                        }
                    else
                        null,
                }),
                .wake => self.rt.wants_frame = true,
                .close_requested,
                .maximized_changed,
                .monitor_added,
                .monitor_removed,
                .pointer_relative,
                .quit_requested,
                => {},
            }

            self.followTyping(self.win);
            if (self.rt.wants_frame or self.rt.wants_layout) self.win.requestFrame();
        }

        fn startDrag(context: *anyopaque, data: window.DragData) bool {
            const self: *Self = @ptrCast(@alignCast(context));

            return self.win.startDrag(data);
        }

        fn followTyping(self: *Self, win: window.Window) void {
            const typing = self.rt.events.isTyping();
            if (typing == self.typing) return;

            self.typing = typing;
            if (typing) win.beginTextInput(.{}) else win.endTextInput();
        }

        fn tell(self: *Self, win: window.Window) void {
            const caret = self.rt.caret orelse return;
            if (self.told != null and std.meta.eql(self.told.?, caret)) return;

            self.told = caret;
            win.setCursorRect(.{
                .x = caret.x,
                .y = caret.y,
                .width = caret.width,
                .height = caret.height,
            });
        }

        fn render(self: *Self, win: window.Window) Error!void {
            const rt = &self.rt;
            const metrics = win.metrics();
            const scale: f32 = @floatCast(metrics.scale);

            if (self.canvas == null) {
                const surface: gfx.Surface = switch (win.nativeHandle()) {
                    .wayland => |native| .{ .wayland = .{
                        .display = native.display,
                        .surface = native.surface,
                    } },
                    .windows => |native| .{ .windows = .{
                        .hwnd = native.hwnd,
                        .instance = native.instance,
                    } },
                    .macos => return error.UnsupportedSurface,
                };
                self.canvas = try .init(self.allocator, .{
                    .surface = surface,
                    .texts = rt.texts,
                    .transparent = self.transparent,
                });
            }

            if (scale != rt.scale) {
                rt.scale = scale;
                rt.restyle();
            }
            rt.now = seconds() - self.started;

            const draw = self.tree.update(.{
                .width = @floatCast(metrics.logical_size.width),
                .height = @floatCast(metrics.logical_size.height),
            });
            if (!draw) return;

            const canvas = &self.canvas.?;
            canvas.begin(.{
                .width = metrics.pixel_size.width,
                .height = metrics.pixel_size.height,
                .scale = scale,
                .background = self.background,
                .time = @floatCast(rt.now),
                .vsync = self.vsync,
            });

            var painter: layout.Painter = .{
                .canvas = canvas,
                .rt = rt,
            };
            rt.caret = null;
            self.tree.paint(&painter);
            self.tell(win);

            try canvas.end();
            if (rt.wants_frame) win.requestFrame();
        }
    };
}

fn copy(context: *anyopaque, text: []const u8) void {
    const app: *window.App = @ptrCast(@alignCast(context));
    app.setClipboard(text);
}

fn paste(context: *anyopaque) []const u8 {
    const app: *window.App = @ptrCast(@alignCast(context));

    return app.clipboard();
}

pub fn run(allocator: std.mem.Allocator, scene: anytype) Error!void {
    const Shown = Host(@TypeOf(scene));
    const Lone = struct {
        host: *Shown,

        pub fn onEvent(self: *@This(), app: *window.App, event: window.Event) void {
            switch (event) {
                .close_requested, .quit_requested => app.quit(),
                else => self.host.onEvent(app, event),
            }
        }
    };

    var app = try window.App.init(allocator);
    defer app.deinit();

    var texts = try gfx.TextSystem.init(allocator);
    defer texts.deinit();

    var lone: Lone = .{ .host = try .open(allocator, &app, &texts, scene) };
    defer lone.host.close();

    try app.run(&lone);

    if (lone.host.failure) |failure| return failure;
}
