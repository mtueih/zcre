const std = @import("std");
const z = @import("root.zig");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 4) {
        std.debug.print("usage: dump <search|full> <pattern> <input>\n", .{});
        return;
    }
    const mode = args[1];
    const pattern = args[2];
    const input = args[3];

    var re = z.RuntimeRegex.init(arena, pattern, .{}) catch {
        std.debug.print("ERR\n", .{});
        return;
    };
    defer re.deinit();

    var caps: [256]usize = undefined;
    const groups = re.captureCount();
    if (groups * 2 > caps.len) {
        std.debug.print("ERR\n", .{});
        return;
    }

    if (std.mem.eql(u8, mode, "full")) {
        if (re.matchCaptures(input, caps[0 .. groups * 2]) == null) {
            std.debug.print("NO\n", .{});
            return;
        }
    } else {
        const range = re.findCaptures(input, caps[0 .. groups * 2]) orelse {
            std.debug.print("NO\n", .{});
            return;
        };
        _ = range;
    }

    std.debug.print("OK", .{});
    for (0..groups * 2) |i| {
        const value = if (caps[i] == std.math.maxInt(usize)) -1 else @as(i64, @intCast(caps[i]));
        std.debug.print(" {d}", .{value});
    }
    std.debug.print("\n", .{});
}
