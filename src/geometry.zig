const std = @import("std");

pub const inf = std.math.inf(f32);

pub const Point = struct {
    x: f32 = 0,
    y: f32 = 0,

    pub fn plus(self: Point, other: Point) Point {
        return .{
            .x = self.x + other.x,
            .y = self.y + other.y,
        };
    }

    pub fn minus(self: Point, other: Point) Point {
        return .{
            .x = self.x - other.x,
            .y = self.y - other.y,
        };
    }
};

pub const Extent = struct {
    width: f32 = 0,
    height: f32 = 0,

    pub fn eql(self: Extent, other: Extent) bool {
        return self.width == other.width and self.height == other.height;
    }

    pub fn contains(self: Extent, at: Point) bool {
        return at.x >= 0 and
            at.x < self.width and
            at.y >= 0 and
            at.y < self.height;
    }
};

pub const Bounds = struct {
    x: f32 = 0,
    y: f32 = 0,
    width: f32 = 0,
    height: f32 = 0,
};

pub const Insets = struct {
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    left: f32 = 0,

    pub fn all(inset: f32) Insets {
        return xy(inset, inset);
    }

    pub fn xy(x: f32, y: f32) Insets {
        return .{
            .top = y,
            .right = x,
            .bottom = y,
            .left = x,
        };
    }
};

pub const Alignment = struct {
    x: f32 = 0.5,
    y: f32 = 0.5,

    pub const top_left: Alignment = .{
        .x = 0,
        .y = 0,
    };
    pub const top: Alignment = .{
        .x = 0.5,
        .y = 0,
    };
    pub const top_right: Alignment = .{
        .x = 1,
        .y = 0,
    };
    pub const left: Alignment = .{
        .x = 0,
        .y = 0.5,
    };
    pub const center: Alignment = .{
        .x = 0.5,
        .y = 0.5,
    };
    pub const right: Alignment = .{
        .x = 1,
        .y = 0.5,
    };
    pub const bottom_left: Alignment = .{
        .x = 0,
        .y = 1,
    };
    pub const bottom: Alignment = .{
        .x = 0.5,
        .y = 1,
    };
    pub const bottom_right: Alignment = .{
        .x = 1,
        .y = 1,
    };

    pub fn place(self: Alignment, outer: Extent, inner: Extent) Point {
        return .{
            .x = (outer.width - inner.width) * self.x,
            .y = (outer.height - inner.height) * self.y,
        };
    }
};

pub const Constraint = struct {
    min: Extent = .{},
    max: Extent = .{
        .width = inf,
        .height = inf,
    },

    pub fn tight(size: Extent) Constraint {
        return .{
            .min = size,
            .max = size,
        };
    }

    pub fn loosen(self: Constraint) Constraint {
        return .{ .max = self.max };
    }

    pub fn eql(self: Constraint, other: Constraint) bool {
        return self.min.eql(other.min) and self.max.eql(other.max);
    }

    pub fn constrain(self: Constraint, size: Extent) Extent {
        return .{
            .width = std.math.clamp(
                size.width,
                self.min.width,
                self.max.width,
            ),
            .height = std.math.clamp(
                size.height,
                self.min.height,
                self.max.height,
            ),
        };
    }

    pub fn biggest(self: Constraint) Extent {
        return .{
            .width = if (std.math.isInf(self.max.width))
                self.min.width
            else
                self.max.width,
            .height = if (std.math.isInf(self.max.height))
                self.min.height
            else
                self.max.height,
        };
    }

    pub fn deflate(
        self: Constraint,
        horizontal: f32,
        vertical: f32,
    ) Constraint {
        return .{
            .min = .{
                .width = @max(0, self.min.width - horizontal),
                .height = @max(0, self.min.height - vertical),
            },
            .max = .{
                .width = @max(0, self.max.width - horizontal),
                .height = @max(0, self.max.height - vertical),
            },
        };
    }
};

test "constrain clamps to the range" {
    const constraint: Constraint = .{
        .min = .{
            .width = 10,
            .height = 10,
        },
        .max = .{
            .width = 100,
            .height = inf,
        },
    };
    const size = constraint.constrain(.{
        .width = 500,
        .height = 2,
    });

    try std.testing.expectEqual(@as(f32, 100), size.width);
    try std.testing.expectEqual(@as(f32, 10), size.height);
}

test "alignment places the inner extent" {
    const at = Alignment.bottom_right.place(.{
        .width = 100,
        .height = 50,
    }, .{
        .width = 20,
        .height = 10,
    });

    try std.testing.expectEqual(@as(f32, 80), at.x);
    try std.testing.expectEqual(@as(f32, 40), at.y);
}
