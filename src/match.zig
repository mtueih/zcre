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

/// Errors from the runtime capture APIs.  `CapturesBufferTooSmall` means the
/// caller's capture-slot buffer cannot hold every group; it is deliberately
/// distinct from "no match", which is reported as `null`.
pub const MatchError = error{CapturesBufferTooSmall};

/// Linear scan of the pattern's capture-name table.
fn groupForName(
    names: []const program.Name,
    names_blob: []const u8,
    name: []const u8,
) ?usize {
    for (names) |entry| {
        const candidate = names_blob[entry.offset..][0..entry.len];
        if (std.mem.eql(u8, candidate, name)) return entry.group;
    }
    return null;
}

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
            return self.namedRuntime(name);
        }

        /// Runtime-name variant of `named`, useful for replacement strings.
        pub fn namedRuntime(self: Self, name: []const u8) ?[]const u8 {
            const group = groupForName(self.names, self.names_blob, name) orelse return null;
            return self.capture(group);
        }

        pub fn all(self: Self) [group_count + 1]?[]const u8 {
            var result: [group_count + 1]?[]const u8 = undefined;
            for (0..group_count + 1) |i| result[i] = self.capture(i);
            return result;
        }
    };
}

/// Untyped, null-safe view over runtime capture slots — the runtime
/// counterpart of `Match`.  Unlike the raw `[]usize` capture slots, unset
/// groups surface as `null` instead of leaking the engine's internal
/// sentinel, and named groups are looked up by name.
pub const CaptureView = struct {
    input: []const u8,
    /// Capture slots, `2 * captureCount()` entries; `caps[2*i]` /
    /// `caps[2*i+1]` are the start and end of group `i`.
    caps: []const usize,
    names: []const program.Name = &.{},
    names_blob: []const u8 = "",

    pub fn start(self: CaptureView) usize {
        return self.caps[0];
    }

    pub fn end(self: CaptureView) usize {
        return self.caps[1];
    }

    pub fn range(self: CaptureView) Range {
        return .{ .start = self.caps[0], .end = self.caps[1] };
    }

    pub fn slice(self: CaptureView) []const u8 {
        return self.input[self.caps[0]..self.caps[1]];
    }

    pub fn captureCount(self: CaptureView) usize {
        return self.caps.len / 2;
    }

    pub fn capture(self: CaptureView, index: usize) ?[]const u8 {
        if (index * 2 + 1 >= self.caps.len) return null;
        const begin = self.caps[index * 2];
        const finish = self.caps[index * 2 + 1];
        if (begin == matcher.unset or finish == matcher.unset) return null;
        if (begin > finish or finish > self.input.len) return null;
        return self.input[begin..finish];
    }

    pub fn named(self: CaptureView, name: []const u8) ?[]const u8 {
        return self.namedRuntime(name);
    }

    pub fn namedRuntime(self: CaptureView, name: []const u8) ?[]const u8 {
        const group = groupForName(self.names, self.names_blob, name) orelse return null;
        return self.capture(group);
    }
};

test "match slices" {
    const M = Match(1);
    var caps = [_]usize{ 2, 7, 3, 6 };
    const m = M.init("xxabbbc", &caps, &.{}, "");
    try std.testing.expectEqualStrings("abbbc", m.slice());
    try std.testing.expectEqualStrings("bbb", m.get(1).?);
    try std.testing.expect(m.get(0) != null);
}

test "capture view" {
    const unset = matcher.unset;
    var caps = [_]usize{ 2, 7, 3, 6, unset, unset };
    const view = CaptureView{
        .input = "xxabbbc",
        .caps = &caps,
        .names = &.{.{ .group = 1, .offset = 0, .len = 1 }},
        .names_blob = "x",
    };
    try std.testing.expectEqualStrings("abbbc", view.slice());
    try std.testing.expectEqualStrings("bbb", view.capture(1).?);
    try std.testing.expect(view.capture(2) == null); // unset group -> null
    try std.testing.expect(view.capture(3) == null); // out of range
    try std.testing.expectEqualStrings("bbb", view.named("x").?);
    try std.testing.expect(view.named("nope") == null);
    try std.testing.expectEqual(@as(usize, 3), view.captureCount());
}
