const std = @import("std");

const Runtime = @import("runtime.zig").Runtime;
const state = @import("state.zig");
const Context = state.Context;
const Header = @import("tree.zig").Header;

pub const Ticket = struct {
    // Only the UI thread reads and writes this.
    alive: bool = true,
    holders: std.atomic.Value(usize) = .init(1),

    pub fn retain(self: *Ticket) *Ticket {
        _ = self.holders.fetchAdd(1, .monotonic);

        return self;
    }

    pub fn release(self: *Ticket, allocator: std.mem.Allocator) void {
        if (self.holders.fetchSub(1, .acq_rel) == 1) allocator.destroy(self);
    }
};

pub const Found = struct {
    state: *anyopaque,
    header: *Header,
    mask: []const usize,
};

pub const Finder = *const fn (*anyopaque, *Runtime, []const u8) ?Found;

pub const Task = struct {
    next: ?*Task = null,
    finish: *const fn (*Task, *Runtime) void,
};

// Any thread pushes and only the UI thread drains.
pub const Queue = struct {
    head: std.atomic.Value(?*Task) = .init(null),
    pending: std.atomic.Value(usize) = .init(0),

    pub fn push(self: *Queue, task: *Task) void {
        var seen = self.head.load(.acquire);
        while (true) {
            task.next = seen;
            seen = self.head.cmpxchgWeak(seen, task, .release, .acquire) orelse return;
        }
    }

    pub fn drain(self: *Queue, rt: *Runtime) void {
        var newest = self.head.swap(null, .acq_rel);
        var oldest: ?*Task = null;
        while (newest) |task| {
            newest = task.next;
            task.next = oldest;
            oldest = task;
        }

        while (oldest) |task| {
            oldest = task.next;
            task.finish(task, rt);
            _ = self.pending.fetchSub(1, .release);
        }
    }
};

const Target = struct {
    found: Found,
    ticket: *Ticket,

    fn of(rt: *Runtime, found: Found) ?Target {
        const ticket = found.header.ticketFor(rt.allocator) orelse return null;

        return .{
            .found = found,
            .ticket = ticket.retain(),
        };
    }

    fn mark(self: Target, rt: *Runtime) void {
        self.found.header.mark(self.found.mask);
        rt.wants_frame = true;
    }
};

fn Asked(Extra: type, comptime func: anytype) []const type {
    var Types: []const type = &.{};

    for (state.Params(func), 0..) |Param, i| {
        switch (state.classify(Param.?, Extra, i)) {
            .context, .extra => {},
            .own_read, .own_write => |T| Types = Types ++ [_]type{T},
            .reads => |Wanted| for (0..Wanted.reads.len) |at| {
                Types = Types ++ [_]type{Wanted.reads[at]};
            },
            .writes => |Wanted| for (0..Wanted.writes.len) |at| {
                Types = Types ++ [_]type{Wanted.writes[at]};
            },
        }
    }

    return Types;
}

fn invoke(
    comptime func: anytype,
    rt: *Runtime,
    targets: []const Target,
    extra: anytype,
) void {
    const Extra = @TypeOf(extra);
    var args: std.meta.ArgsTuple(@TypeOf(func)) = undefined;
    comptime var next: usize = 0;

    inline for (comptime state.Params(func), 0..) |Param, i| {
        switch (comptime state.classify(Param.?, Extra, i)) {
            .context => args[i] = .{
                .rt = rt,
                .arena = &rt.scratch,
            },
            .extra => args[i] = extra,
            .own_read, .own_write => {
                args[i] = @ptrCast(@alignCast(targets[next].found.state));
                next += 1;
            },
            .reads => |Wanted| inline for (0..Wanted.reads.len) |at| {
                const found = targets[next].found;
                args[i].pointers[at] = @ptrCast(@alignCast(found.state));
                next += 1;
            },
            .writes => |Wanted| {
                args[i].rt = rt;
                inline for (0..Wanted.writes.len) |at| {
                    const found = targets[next].found;
                    args[i].pointers[at] = @ptrCast(@alignCast(found.state));
                    args[i].found[at] = found;
                    next += 1;
                }
            },
        }
    }

    _ = @call(.auto, func, args);
}

fn alive(targets: []const Target) bool {
    for (targets) |target|
        if (!target.ticket.alive) return false;

    return true;
}

fn release(rt: *Runtime, targets: []const Target) void {
    for (targets) |target| target.ticket.release(rt.allocator);
}

pub fn start(cx: Context, spec: anytype) void {
    const action = spec.action;
    const then = spec.then;
    const Result = state.Returns(action);
    const Types: []const type = comptime Asked(Result, then);
    const rt = cx.rt;

    const Job = struct {
        task: Task,
        rt: *Runtime,
        args: std.meta.ArgsTuple(@TypeOf(action)),
        result: Result = undefined,
        targets: [Types.len]Target = undefined,

        const Job = @This();

        fn work(self: *Job) void {
            // Once it is pushed, the UI thread may free the job.
            const runtime = self.rt;
            self.result = @call(.auto, action, self.args);
            runtime.tasks.push(&self.task);
            runtime.wake();
        }

        fn finish(task: *Task, runtime: *Runtime) void {
            const job: *Job = @fieldParentPtr("task", task);
            defer runtime.allocator.destroy(job);
            defer release(runtime, &job.targets);

            if (!alive(&job.targets)) return;

            invoke(then, runtime, &job.targets, job.result);
            for (job.targets) |target| target.mark(runtime);
        }
    };

    const find = cx.find orelse return;
    const job = rt.allocator.create(Job) catch return;
    job.* = .{
        .task = .{ .finish = Job.finish },
        .rt = rt,
        .args = undefined,
    };
    inline for (0..job.args.len) |i| job.args[i] = spec.args[i];

    inline for (Types, 0..) |T, i| {
        const target = lookup: {
            const found = find(cx.site.?, rt, @typeName(T)) orelse break :lookup null;

            break :lookup Target.of(rt, found);
        };
        job.targets[i] = target orelse {
            release(rt, job.targets[0..i]);
            rt.allocator.destroy(job);

            return;
        };
    }

    _ = rt.tasks.pending.fetchAdd(1, .monotonic);
    const thread = std.Thread.spawn(.{}, Job.work, .{job}) catch {
        _ = rt.tasks.pending.fetchSub(1, .release);
        release(rt, &job.targets);
        rt.allocator.destroy(job);

        return;
    };
    thread.detach();
}

pub fn Handle(T: type) type {
    return struct {
        rt: *Runtime,
        target: Target,

        const Self = @This();

        pub fn init(rt: *Runtime, found: Found) ?Self {
            return .{
                .rt = rt,
                .target = Target.of(rt, found) orelse return null,
            };
        }

        pub fn deinit(self: Self) void {
            self.target.ticket.release(self.rt.allocator);
        }

        pub fn run(self: Self, comptime func: anytype, args: anytype) void {
            const Call = struct {
                task: Task,
                target: Target,
                args: @TypeOf(args),

                const Call = @This();

                fn finish(task: *Task, runtime: *Runtime) void {
                    const call: *Call = @fieldParentPtr("task", task);
                    defer runtime.allocator.destroy(call);
                    defer call.target.ticket.release(runtime.allocator);

                    if (!call.target.ticket.alive) return;

                    const held: *T = @ptrCast(@alignCast(call.target.found.state));
                    _ = @call(.auto, func, .{held} ++ call.args);
                    call.target.mark(runtime);
                }
            };

            const call = self.rt.allocator.create(Call) catch return;
            call.* = .{
                .task = .{ .finish = Call.finish },
                .target = .{
                    .found = self.target.found,
                    .ticket = self.target.ticket.retain(),
                },
                .args = args,
            };

            _ = self.rt.tasks.pending.fetchAdd(1, .monotonic);
            self.rt.tasks.push(&call.task);
            self.rt.wake();
        }
    };
}
