/// Re-exported graphics library module.
pub const gfx = @import("gfx");
/// Re-exported windowing library module.
pub const window = @import("window");

const std = @import("std");

test {
    std.testing.refAllDecls(@This());
}
