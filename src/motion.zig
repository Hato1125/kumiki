const std = @import("std");

pub const Curve = union(enum) {
    bezier: [4]f32,
    ease_in,
    ease_in_out,
    ease_out,
    linear,

    pub fn apply(self: Curve, progress: f32) f32 {
        return switch (self) {
            .bezier => |points| bezierAt(points, progress),
            .ease_in => progress * progress * progress,
            .ease_in_out => if (progress < 0.5)
                4 * progress * progress * progress
            else
                1 - std.math.pow(f32, 2 - 2 * progress, 3) / 2,
            .ease_out => 1 - std.math.pow(f32, 1 - progress, 3),
            .linear => progress,
        };
    }
};

fn bezierCoordinate(first: f32, second: f32, along: f32) f32 {
    const rest = 1 - along;

    return 3 * rest * rest * along * first +
        3 * rest * along * along * second +
        along * along * along;
}

fn bezierAt(points: [4]f32, target: f32) f32 {
    if (target <= 0) return 0;
    if (target >= 1) return 1;

    var low: f32 = 0;
    var high: f32 = 1;

    for (0..24) |_| {
        const middle = (low + high) / 2;
        if (bezierCoordinate(points[0], points[2], middle) < target)
            low = middle
        else
            high = middle;
    }

    return bezierCoordinate(points[1], points[3], (low + high) / 2);
}

pub const Tween = struct {
    duration: f32 = 0.25,
    curve: Curve = .ease_in_out,
};

pub const Spring = struct {
    damping: f32 = 1,
    stiffness: f32 = 300,

    const tolerance = 0.001;

    pub fn offset(self: Spring, distance: f32, velocity: f32, time: f32) f32 {
        const frequency = @sqrt(self.stiffness);
        const ratio = self.damping;
        const decay = ratio * frequency;

        if (ratio < 1) {
            const damped = frequency * @sqrt(1 - ratio * ratio);
            const swing = (velocity + decay * distance) / damped;
            const cosine = @cos(damped * time);
            const sine = @sin(damped * time);

            return @exp(-decay * time) * (distance * cosine + swing * sine);
        }

        if (ratio == 1) {
            const drift = velocity + frequency * distance;

            return (distance + drift * time) * @exp(-frequency * time);
        }

        const root = frequency * @sqrt(ratio * ratio - 1);
        const slow = root - decay;
        const fast = -root - decay;
        const first = (velocity - fast * distance) / (slow - fast);
        const second = distance - first;

        return first * @exp(slow * time) + second * @exp(fast * time);
    }

    pub fn speed(self: Spring, distance: f32, velocity: f32, time: f32) f32 {
        const step = 0.0005;
        const before = self.offset(distance, velocity, @max(0, time - step));
        const after = self.offset(distance, velocity, time + step);

        return (after - before) / (time + step - @max(0, time - step));
    }

    pub fn settleTime(self: Spring) f32 {
        const frequency = @sqrt(self.stiffness);
        const ratio = self.damping;
        const decades = -@log(@as(f32, tolerance));

        if (ratio < 1) return decades / (ratio * frequency);
        // (1 + x) * exp(-x) falls below the tolerance at x = 9.2334.
        if (ratio == 1) return 9.2334 / frequency;

        return decades / (frequency * (ratio - @sqrt(ratio * ratio - 1)));
    }
};

pub const Motion = union(enum) {
    instant,
    spring: Spring,
    tween: Tween,

    fn duration(self: Motion) f32 {
        return switch (self) {
            .instant => 0,
            .spring => |physics| physics.settleTime(),
            .tween => |timed| timed.duration,
        };
    }
};

pub fn tween(options: Tween) Motion {
    return .{ .tween = options };
}

pub fn spring(options: Spring) Motion {
    return .{ .spring = options };
}

pub fn same(T: type, first: T, second: T) bool {
    switch (@typeInfo(T)) {
        .pointer => |pointer| {
            if (pointer.size != .slice) return first == second;
            if (first.len != second.len) return false;
            if (first.ptr == second.ptr) return true;

            for (first, second) |first_item, second_item|
                if (!same(pointer.child, first_item, second_item)) return false;

            return true;
        },
        .@"struct" => |info| {
            inline for (info.field_names, info.field_types) |name, Field| {
                const left = @field(first, name);
                const right = @field(second, name);
                if (!same(Field, left, right)) return false;
            }

            return true;
        },
        .optional => |optional| {
            const left = first orelse return second == null;
            const right = second orelse return false;

            return same(optional.child, left, right);
        },
        .array => |array| {
            for (first, second) |first_item, second_item|
                if (!same(array.child, first_item, second_item)) return false;

            return true;
        },
        .@"union" => return std.meta.eql(first, second),
        else => return first == second,
    }
}

pub fn count(T: type) usize {
    return switch (@typeInfo(T)) {
        .float, .int => 1,
        .@"struct" => |info| total: {
            var numbers: usize = 0;
            for (info.field_types) |Field| numbers += count(Field);

            break :total numbers;
        },
        .optional => |optional| count(optional.child),
        .array => |array| array.len * count(array.child),
        else => 0,
    };
}

fn read(T: type, value: T, into: []f32) void {
    switch (@typeInfo(T)) {
        .float => into[0] = @floatCast(value),
        .int => into[0] = @floatFromInt(value),
        .@"struct" => |info| {
            comptime var at: usize = 0;
            inline for (info.field_names, info.field_types) |name, Field| {
                const size = comptime count(Field);
                read(Field, @field(value, name), into[at..][0..size]);
                at += size;
            }
        },
        .optional => |optional| {
            if (value) |held| read(optional.child, held, into);
        },
        .array => |array| {
            const size = comptime count(array.child);
            for (value, 0..) |item, i|
                read(array.child, item, into[i * size ..][0..size]);
        },
        else => {},
    }
}

fn written(T: type, base: T, from: []const f32) T {
    switch (@typeInfo(T)) {
        .float => return @floatCast(from[0]),
        .int => return std.math.lossyCast(T, @round(from[0])),
        .@"struct" => |info| {
            var result = base;
            comptime var at: usize = 0;
            inline for (info.field_names, info.field_types) |name, Field| {
                const size = comptime count(Field);
                const part = from[at..][0..size];
                @field(result, name) = written(Field, @field(base, name), part);
                at += size;
            }

            return result;
        },
        .optional => |optional| {
            const held = base orelse return null;

            return written(optional.child, held, from);
        },
        .array => |array| {
            var result = base;
            const size = comptime count(array.child);
            for (&result, 0..) |*item, i| {
                const part = from[i * size ..][0..size];
                item.* = written(array.child, item.*, part);
            }

            return result;
        },
        else => return base,
    }
}

pub fn Moving(T: type) type {
    const numbers = count(T);
    if (numbers == 0)
        @compileError(@typeName(T) ++ " holds no number to animate");

    return struct {
        target: T = undefined,
        from: [numbers]f32 = undefined,
        velocity: [numbers]f32 = @splat(0),
        start: f64 = 0,
        started: bool = false,
        running: bool = false,

        const Self = @This();

        pub fn retarget(self: *Self, how: Motion, next: T, now: f64) void {
            if (!self.started or how == .instant) {
                self.target = next;
                self.started = true;
                self.running = false;

                return;
            }
            if (same(T, next, self.target)) return;

            var shown: [numbers]f32 = undefined;
            var speeds: [numbers]f32 = @splat(0);
            self.sample(how, now, &shown, &speeds);

            self.from = shown;
            self.velocity = speeds;
            self.target = next;
            self.start = now;
            self.running = true;
        }

        fn sample(
            self: *const Self,
            how: Motion,
            now: f64,
            shown: *[numbers]f32,
            speeds: *[numbers]f32,
        ) void {
            var goal: [numbers]f32 = undefined;
            read(T, self.target, &goal);
            if (!self.running) {
                shown.* = goal;

                return;
            }

            const elapsed: f32 = @floatCast(now - self.start);
            switch (how) {
                .instant => shown.* = goal,
                .spring => |physics| for (0..numbers) |i| {
                    const distance = self.from[i] - goal[i];
                    const speed = self.velocity[i];
                    shown[i] = goal[i] + physics.offset(distance, speed, elapsed);
                    speeds[i] = physics.speed(distance, speed, elapsed);
                },
                .tween => |timed| {
                    const progress = if (timed.duration <= 0)
                        1
                    else
                        std.math.clamp(elapsed / timed.duration, 0, 1);
                    const eased = timed.curve.apply(progress);

                    for (0..numbers) |i|
                        shown[i] = self.from[i] + (goal[i] - self.from[i]) * eased;
                },
            }
        }

        pub fn at(self: *Self, how: Motion, now: f64) T {
            if (!self.running) return self.target;

            const elapsed: f32 = @floatCast(now - self.start);
            if (elapsed >= how.duration()) {
                self.running = false;

                return self.target;
            }

            var shown: [numbers]f32 = undefined;
            var speeds: [numbers]f32 = undefined;
            self.sample(how, now, &shown, &speeds);

            return written(T, self.target, &shown);
        }
    };
}

test "a tween moves between the values" {
    var moving: Moving(f32) = .{};
    const how = tween(.{
        .duration = 1,
        .curve = .linear,
    });

    moving.retarget(how, 10, 0);
    try std.testing.expectEqual(@as(f32, 10), moving.at(how, 0));

    moving.retarget(how, 20, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 15), moving.at(how, 1.5), 0.001);
    try std.testing.expectEqual(@as(f32, 20), moving.at(how, 2.5));
    try std.testing.expect(!moving.running);
}

test "a spring keeps its speed when the target changes" {
    var moving: Moving(f32) = .{};
    const how = spring(.{});

    moving.retarget(how, 0, 0);
    moving.retarget(how, 100, 0);
    moving.retarget(how, 0, 0.05);

    try std.testing.expect(moving.velocity[0] > 0);
    try std.testing.expect(moving.at(how, 0.06) > moving.from[0]);
}

test "the numbers inside a struct move and the rest switches" {
    const Tag = struct {
        name: []const u8,
        width: f32,
    };
    var moving: Moving(Tag) = .{};
    const how = tween(.{
        .duration = 1,
        .curve = .linear,
    });

    moving.retarget(how, .{
        .name = "a",
        .width = 0,
    }, 0);
    moving.retarget(how, .{
        .name = "b",
        .width = 10,
    }, 0);
    const shown = moving.at(how, 0.5);

    try std.testing.expectEqualStrings("b", shown.name);
    try std.testing.expectApproxEqAbs(@as(f32, 5), shown.width, 0.001);
}
