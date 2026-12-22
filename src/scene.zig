const gfx = @import("gfx");
const window = @import("window");

pub fn check(Scene: type) void {
    const names = .{
        "root",
        "fonts",
        "background",
        "vsync",
    };
    for (0..names.len) |i|
        if (@typeInfo(Scene) != .@"struct" or !@hasField(Scene, names[i]))
            @compileError(@typeName(Scene) ++ " is not a scene: it has no " ++ names[i]);

    if (!@hasDecl(Scene, "open"))
        @compileError(@typeName(Scene) ++ " is not a scene: it has no open");
}

pub fn Window(Root: type) type {
    return struct {
        root: Root,
        title: [:0]const u8 = "kumiki",
        app_id: [:0]const u8 = "kumiki",
        width: u32 = 800,
        height: u32 = 600,
        fonts: []const [:0]const u8 = &.{},
        background: gfx.Color = .white,
        vsync: bool = true,

        pub fn open(self: @This(), app: *window.App) window.Error!window.Window {
            return app.createWindow(.{
                .title = self.title,
                .app_id = self.app_id,
                .width = self.width,
                .height = self.height,
            });
        }
    };
}
