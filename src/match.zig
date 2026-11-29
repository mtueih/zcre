//! Typed match results for compile-time-compiled patterns.

const std = @import("std");
const matcher = @import("matcher.zig");
const program = @import("program.zig");

pub const Range = struct {
    start: usize,
    end: usize,

    pub fn len(self: Range) usize {
        return self.end - self.start;
    }

    pub fn slice(self: Range, input: []const u8) []const u8 {
        return input[self.start..self.end];
    }
};

pub fn Match(comptime group_count: usize) type {
    const slot_count = 2 * (group_count + 1);
    return struct {
        const Self = @This();

        input: []const u8,
        caps: [slot_count]usize,
        names: []const program.Name = &.{},
        names_blob: []const u8 = "",

        pub fn init(
            input: []const u8,
            caps: *const [slot_count]usize,
            names: []const program.Name,
            names_blob: []const u8,
        ) Self {
            return .{
                .input = input,
                .caps = caps.*,
                .names = names,
                .names_blob = names_blob,
            };
        }

        pub fn start(self: Self) usize {
            return self.caps[0];
        }

        pub fn end(self: Self) usize {
            return self.caps[1];
        }

        pub fn range(self: Self) Range {
            return .{ .start = self.caps[0], .end = self.caps[1] };
        }

        pub fn slice(self: Self) []const u8 {
            return self.input[self.caps[0]..self.caps[1]];
        }

        pub fn captureCount(self: Self) usize {
            _ = self;
            return group_count + 1;
        }

        pub fn capture(self: Self, index: usize) ?[]const u8 {
            if (index > group_count) return null;
            const begin = self.caps[index * 2];
            const finish = self.caps[index * 2 + 1];
            if (begin == matcher.unset or finish == matcher.unset) return null;
            if (begin > finish or finish > self.input.len) return null;
            return self.input[begin..finish];
        }

        pub fn get(self: Self, comptime index: usize) ?[]const u8 {
            if (index > group_count) {
                @compileError("capture index is out of range for this pattern");
            }
            return self.capture(index);
        }

        pub fn named(self: Self, comptime name: []const u8) ?[]const u8 {
            for (self.names) |entry| {
                const candidate = self.names_blob[entry.offset..][0..entry.len];
                if (std.mem.eql(u8, candidate, name)) {
                    return self.capture(entry.group);
                }
            }
            return null;
        }

        /// Runtime-name variant of `named`, useful for replacement strings.
        pub fn namedRuntime(self: Self, name: []const u8) ?[]const u8 {
            for (self.names) |entry| {
                const candidate = self.names_blob[entry.offset..][0..entry.len];
                if (std.mem.eql(u8, candidate, name)) {
                    return self.capture(entry.group);
                }
            }
            return null;
        }

        pub fn all(self: Self) [group_count + 1]?[]const u8 {
            var result: [group_count + 1]?[]const u8 = undefined;
            for (0..group_count + 1) |i| result[i] = self.capture(i);
            return result;
        }
    };
}

test "match slices" {
    const M = Match(1);
    var caps = [_]usize{ 2, 7, 3, 6 };
    const m = M.init("xxabbbc", &caps, &.{}, "");
    try std.testing.expectEqualStrings("abbbc", m.slice());
    try std.testing.expectEqualStrings("bbb", m.get(1).?);
    try std.testing.expect(m.get(0) != null);
}
