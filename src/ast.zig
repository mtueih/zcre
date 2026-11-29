//! Index-based abstract syntax tree.
//!
//! Nodes contain only integers and indices into flat arrays.  This is
//! deliberate: Zig's comptime interpreter cannot dereference allocator-backed
//! pointers to types without a well-defined layout, so pointers and slices in
//! the AST would make `zcre.regex("...")` impossible to evaluate at compile
//! time.

const std = @import("std");

pub const tag_empty: u8 = 0;
pub const tag_literal: u8 = 1;
pub const tag_class: u8 = 2;
pub const tag_any: u8 = 3;
pub const tag_anchor: u8 = 4;
pub const tag_concat: u8 = 5;
pub const tag_alternation: u8 = 6;
pub const tag_repeat: u8 = 7;
pub const tag_group: u8 = 8;
pub const tag_look: u8 = 9;
pub const tag_backref: u8 = 10;
pub const tag_atomic: u8 = 11;

pub const flag_icase: u8 = 1 << 0;
pub const flag_negated: u8 = 1 << 1;
pub const flag_dotall: u8 = 1 << 0;
pub const flag_greedy: u8 = 1 << 0;
pub const flag_possessive: u8 = 1 << 1;
pub const flag_ahead: u8 = 1 << 0;
pub const flag_positive: u8 = 1 << 1;

/// Unbounded repeat marker stored in `Node.p2` as `max + 1`.
pub const unbounded: u32 = 0;

pub const Anchor = enum(u8) {
    begin_text,
    end_text,
    end_text_optional,
    begin_line,
    end_line,
    word_boundary,
    not_word_boundary,
    start_of_match,
};

pub const Range = extern struct {
    lo: u8,
    hi: u8,
};

/// A node.  The meaning of `p0..p3` depends on `tag`.
pub const Node = extern struct {
    tag: u8,
    flags: u8,
    reserved: u16,
    p0: u32,
    p1: u32,
    p2: u32,
    p3: u32,
};

pub const Name = extern struct {
    offset: u32,
    len: u32,
    group: u32,
};

pub const Parsed = struct {
    nodes: []const Node,
    children: []const u32,
    ranges: []const Range,
    names: []const Name,
    root: u32,
    group_count: u32,
};

pub const Arena = struct {
    allocator: std.mem.Allocator,
    nodes: std.ArrayList(Node) = .empty,
    children: std.ArrayList(u32) = .empty,
    ranges: std.ArrayList(Range) = .empty,
    names: std.ArrayList(Name) = .empty,

    pub fn init(allocator: std.mem.Allocator) Arena {
        return .{ .allocator = allocator };
    }

    pub fn addNode(self: *Arena, node: Node) !u32 {
        try self.nodes.append(self.allocator, node);
        return @intCast(self.nodes.items.len - 1);
    }

    pub fn newNode(self: *Arena, tag: u8, flags: u8) !u32 {
        return self.addNode(.{
            .tag = tag,
            .flags = flags,
            .reserved = 0,
            .p0 = 0,
            .p1 = 0,
            .p2 = 0,
            .p3 = 0,
        });
    }

    pub fn empty(self: *Arena) !u32 {
        return self.newNode(tag_empty, 0);
    }

    pub fn literal(self: *Arena, byte: u8, case_insensitive: bool) !u32 {
        const index = try self.newNode(tag_literal, if (case_insensitive) flag_icase else 0);
        self.nodes.items[index].p0 = byte;
        return index;
    }

    pub fn addChildren(self: *Arena, ids: []const u32) !struct { start: u32, len: u32 } {
        const start: u32 = @intCast(self.children.items.len);
        try self.children.appendSlice(self.allocator, ids);
        return .{ .start = start, .len = @intCast(ids.len) };
    }

    pub fn list(self: *Arena, tag: u8, ids: []const u32) !u32 {
        const span = try self.addChildren(ids);
        const index = try self.newNode(tag, 0);
        self.nodes.items[index].p0 = span.start;
        self.nodes.items[index].p1 = span.len;
        return index;
    }

    pub fn addRanges(self: *Arena, ranges: []const Range) !struct { start: u32, len: u32 } {
        const start: u32 = @intCast(self.ranges.items.len);
        try self.ranges.appendSlice(self.allocator, ranges);
        return .{ .start = start, .len = @intCast(ranges.len) };
    }

    pub fn finish(self: *Arena, root: u32, group_count: u32) !Parsed {
        return .{
            .nodes = try self.nodes.toOwnedSlice(self.allocator),
            .children = try self.children.toOwnedSlice(self.allocator),
            .ranges = try self.ranges.toOwnedSlice(self.allocator),
            .names = try self.names.toOwnedSlice(self.allocator),
            .root = root,
            .group_count = group_count,
        };
    }
};

pub fn childrenOf(parsed: *const Parsed, node: Node) []const u32 {
    return parsed.children[node.p0..][0..node.p1];
}

pub fn rangesOf(parsed: *const Parsed, node: Node) []const Range {
    return parsed.ranges[node.p0..][0..node.p1];
}

pub fn repeatMax(node: Node) ?u32 {
    if (node.p2 == unbounded) return null;
    return node.p2 - 1;
}

pub fn isZeroWidth(parsed: *const Parsed, index: u32) bool {
    const node = parsed.nodes[index];
    return switch (node.tag) {
        tag_empty, tag_anchor, tag_look => true,
        tag_group, tag_atomic => isZeroWidth(parsed, node.p0),
        tag_concat, tag_alternation => blk: {
            for (childrenOf(parsed, node)) |child| {
                if (!isZeroWidth(parsed, child)) break :blk false;
            }
            break :blk true;
        },
        tag_repeat => blk: {
            const max = repeatMax(node);
            if (max != null and max.? == 0) break :blk true;
            break :blk isZeroWidth(parsed, node.p0);
        },
        else => false,
    };
}

test "arena creates nodes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var arena = Arena.init(arena_state.allocator());
    const a = try arena.literal('a', false);
    const b = try arena.literal('b', false);
    const root = try arena.list(tag_concat, &.{ a, b });
    const parsed = try arena.finish(root, 0);
    try std.testing.expectEqual(@as(usize, 2), childrenOf(&parsed, parsed.nodes[root]).len);
}
