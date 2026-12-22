const gfx = @import("gfx");
const std = @import("std");
const window = @import("window");

const Events = @import("events.zig").Events;
const geometry = @import("geometry.zig");
const Bounds = geometry.Bounds;
const Extent = geometry.Extent;
const Queue = @import("task.zig").Queue;

const LoadedFont = struct {
    name: []const u8,
    font: gfx.Font,
};

pub const Clipboard = struct {
    context: *anyopaque,
    write: *const fn (*anyopaque, []const u8) void,
    read: *const fn (*anyopaque) []const u8,
};

pub const Runtime = struct {
    allocator: std.mem.Allocator,
    texts: ?*gfx.TextSystem = null,
    fonts: std.ArrayList(LoadedFont) = .empty,
    scale: f32 = 1,
    now: f64 = 0,
    window: Extent = .{},
    wants_frame: bool = true,
    wants_layout: bool = true,
    wants_hover: bool = false,
    generation: u32 = 0,
    in_handler: bool = false,
    events: Events = .{},
    tasks: Queue = .{},
    waker: ?window.Waker = null,
    scratch: std.heap.ArenaAllocator,
    clipboard: ?Clipboard = null,
    copied: std.ArrayList(u8) = .empty,
    caret: ?Bounds = null,

    pub fn init(allocator: std.mem.Allocator) Runtime {
        return .{
            .allocator = allocator,
            .scratch = .init(allocator),
        };
    }

    pub fn deinit(self: *Runtime) void {
        // The threads that still work hold on to this runtime.
        while (self.tasks.pending.load(.acquire) > 0) {
            self.tasks.drain(self);
            std.Thread.yield() catch {
                // Waiting goes on without giving the processor away.
            };
        }

        for (self.fonts.items) |loaded| self.allocator.free(loaded.name);
        self.fonts.deinit(self.allocator);
        self.copied.deinit(self.allocator);
        self.scratch.deinit();
    }

    pub fn copy(self: *Runtime, text: []const u8) void {
        if (self.clipboard) |clipboard| return clipboard.write(clipboard.context, text);

        self.copied.clearRetainingCapacity();
        self.copied.appendSlice(self.allocator, text) catch {
            // Nothing is copied when there is no memory for it.
        };
    }

    // The text is good until the next paste.
    pub fn paste(self: *Runtime) []const u8 {
        const clipboard = self.clipboard orelse return self.copied.items;

        return clipboard.read(clipboard.context);
    }

    // Any thread may call this.
    pub fn wake(self: *Runtime) void {
        if (self.waker) |waker| waker.wake();
    }

    pub fn restyle(self: *Runtime) void {
        self.generation +%= 1;
        self.wants_layout = true;
        self.wants_frame = true;
    }

    pub fn addFont(
        self: *Runtime,
        path: [:0]const u8,
    ) (gfx.Error || error{NoTextSystem})!void {
        const texts = self.texts orelse return error.NoTextSystem;
        const loaded = try texts.loadFont(path, .{});
        const name = try self.allocator.dupe(u8, std.Io.Dir.path.stem(path));
        errdefer self.allocator.free(name);

        try self.fonts.append(self.allocator, .{
            .name = name,
            .font = loaded,
        });
        self.restyle();
    }

    pub fn fontNamed(self: *const Runtime, name: []const u8) ?gfx.Font {
        for (self.fonts.items) |loaded|
            if (std.mem.eql(u8, loaded.name, name)) return loaded.font;

        return null;
    }

    pub fn font(self: *const Runtime, name: ?[]const u8) ?gfx.Font {
        const wanted = name orelse return self.defaultFont();

        return self.fontNamed(wanted) orelse self.defaultFont();
    }

    fn defaultFont(self: *const Runtime) ?gfx.Font {
        if (self.fonts.items.len == 0) return null;

        return self.fonts.items[0].font;
    }
};
