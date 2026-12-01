//! Shared replacement-string expansion used by `replaceAll` on both the
//! compile-time and runtime APIs.
//!
//! The replacement template understands `$0`..`$9` (capture groups),
//! `${name}` (named groups) and `$$` (a literal `$`).  A `$` that is not
//! followed by any of these is copied through verbatim.

const std = @import("std");

/// Expand `replacement` onto `output` for one match.  `view` must provide
/// `capture(index: usize) ?[]const u8` (group 0 = the whole match) and
/// `namedRuntime(name: []const u8) ?[]const u8`; both the typed `Match` and
/// the runtime `CaptureView` satisfy this.
pub fn appendReplacement(
    allocator: std.mem.Allocator,
    output: *std.ArrayList(u8),
    replacement: []const u8,
    view: anytype,
) !void {
    var i: usize = 0;
    while (i < replacement.len) {
        const c = replacement[i];
        if (c != '$') {
            try output.append(allocator, c);
            i += 1;
            continue;
        }
        i += 1;
        if (i >= replacement.len) {
            try output.append(allocator, '$');
            break;
        }
        if (replacement[i] == '$') {
            try output.append(allocator, '$');
            i += 1;
            continue;
        }
        if (replacement[i] == '{') {
            i += 1;
            const begin = i;
            while (i < replacement.len and replacement[i] != '}') i += 1;
            if (i >= replacement.len) {
                try output.appendSlice(allocator, replacement[begin - 2 ..]);
                break;
            }
            const name = replacement[begin..i];
            i += 1;
            if (view.namedRuntime(name)) |text| {
                try output.appendSlice(allocator, text);
            }
            continue;
        }
        if (replacement[i] >= '0' and replacement[i] <= '9') {
            const group = replacement[i] - '0';
            i += 1;
            if (view.capture(group)) |text| {
                try output.appendSlice(allocator, text);
            }
            continue;
        }
        try output.append(allocator, '$');
    }
}

test "replacement expansion" {
    const Fake = struct {
        text: []const u8,
        pub fn capture(_: @This(), index: usize) ?[]const u8 {
            return if (index == 0) "abc" else if (index == 1) "b" else null;
        }
        pub fn namedRuntime(_: @This(), name: []const u8) ?[]const u8 {
            return if (std.mem.eql(u8, name, "x")) "b" else null;
        }
    };
    const cases = [_]struct { template: []const u8, want: []const u8 }{
        .{ .template = "[$1]", .want = "[b]" },
        .{ .template = "${x}", .want = "b" },
        .{ .template = "$$", .want = "$" },
        .{ .template = "$0/$1/$2/$9", .want = "abc/b//" }, // unset groups vanish
        .{ .template = "a$-b$", .want = "a$-b$" }, // trailing lone `$`
        .{ .template = "${unclosed", .want = "${unclosed" },
        .{ .template = "$q", .want = "$" }, // unknown escape: bare `$`
    };
    for (cases) |case| {
        var output: std.ArrayList(u8) = .empty;
        defer output.deinit(std.testing.allocator);
        try appendReplacement(std.testing.allocator, &output, case.template, Fake{ .text = "" });
        try std.testing.expectEqualStrings(case.want, output.items);
    }
}
