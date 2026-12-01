const std = @import("std");
const z = @import("zcre");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len == 3 and std.mem.eql(u8, args[1], "--emit-view")) {
        return emitView(arena, args[2]);
    }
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
        const range = re.matchCaptures(input, caps[0 .. groups * 2]) catch {
            std.debug.print("ERR\n", .{});
            return;
        };
        if (range == null) {
            std.debug.print("NO\n", .{});
            return;
        }
    } else {
        const range = re.findCaptures(input, caps[0 .. groups * 2]) catch {
            std.debug.print("ERR\n", .{});
            return;
        };
        if (range == null) {
            std.debug.print("NO\n", .{});
            return;
        }
    }

    std.debug.print("OK", .{});
    for (0..groups * 2) |i| {
        const value = if (caps[i] == std.math.maxInt(usize)) -1 else @as(i64, @intCast(caps[i]));
        std.debug.print(" {d}", .{value});
    }
    std.debug.print("\n", .{});
}

// Emit a comptime-instantiable Zig literal for the compiled program of
// `pattern`, used to keep white-box tests next to the engine they exercise
// without going through the static-frontend generic machinery.
fn emitView(arena: std.mem.Allocator, pattern: []const u8) !void {
    var diag = z.Diagnostic.init();
    var re = z.compileRuntimeDiag(arena, pattern, .{}, &diag) catch {
        std.debug.print("ERR {s} at {d}\n", .{ diag.message, diag.offset });
        return;
    };
    const view = re.program.view();
    std.debug.print("pub const emitted_view: @import(\"program.zig\").View = .{{\n", .{});
    emitItems("insts", view.insts.len, view, "insts");
    emitItems("classes", view.classes.len, view, "classes");
    emitItems("ranges", view.ranges.len, view, "ranges");
    emitItems("subs", view.subs.len, view, "subs");
    emitItems("fast_repeats", view.fast_repeats.len, view, "fast_repeats");
    emitItems("names", view.names.len, view, "names");
    std.debug.print("    .names_blob = \"{f}\",\n", .{std.zig.fmtString(view.names_blob)});
    std.debug.print("    .prefix = \"{f}\",\n", .{std.zig.fmtString(view.prefix)});
    emitMeta(view.meta);
    std.debug.print("}};\n", .{});
}

fn emitMeta(m: anytype) void {
    std.debug.print("    .meta = .{{\n", .{});
    std.debug.print("        .group_count = {d},\n", .{m.group_count});
    std.debug.print("        .min_width = {d},\n", .{m.min_width});
    if (m.max_width) |max| {
        std.debug.print("        .max_width = {d},\n", .{max});
    } else {
        std.debug.print("        .max_width = null,\n", .{});
    }
    std.debug.print("        .prefix_icase = {},\n", .{m.prefix_icase});
    std.debug.print("        .anchored_start = {},\n", .{m.anchored_start});
    std.debug.print("        .literal_only = {},\n", .{m.literal_only});
    std.debug.print("        .look_depth = {d},\n", .{m.look_depth});
    std.debug.print("        .has_backrefs = {},\n", .{m.has_backrefs});
    std.debug.print("        .has_atomic = {},\n", .{m.has_atomic});
    std.debug.print("        .complex = {},\n", .{m.complex});
    std.debug.print("        .mark_count = {d},\n", .{m.mark_count});
    std.debug.print("        .main_end = {d},\n", .{m.main_end});
    std.debug.print("        .required_bytes = .{{ {d}, {d}, {d}, {d} }},\n", .{ m.required_bytes[0], m.required_bytes[1], m.required_bytes[2], m.required_bytes[3] });
    std.debug.print("        .required_byte_filter = {},\n", .{m.required_byte_filter});
    std.debug.print("        .required_byte_single = {},\n", .{m.required_byte_single});
    std.debug.print("        .required_byte = {d},\n", .{m.required_byte});
    std.debug.print("        .first_bytes = .{{ {d}, {d}, {d}, {d} }},\n", .{ m.first_bytes[0], m.first_bytes[1], m.first_bytes[2], m.first_bytes[3] });
    std.debug.print("        .first_byte_filter = {},\n", .{m.first_byte_filter});
    std.debug.print("    }},\n", .{});
}

fn emitItems(comptime name: []const u8, len: usize, view: anytype, comptime field: []const u8) void {
    if (len == 0) {
        std.debug.print("    .{s} = &.{{}},\n", .{name});
        return;
    }
    std.debug.print("    .{s} = &.{{", .{name});
    for (0..len) |i| {
        if (i % 6 == 0) std.debug.print("\n       ", .{});
        const item = @field(view, field)[i];
        if (comptime std.mem.eql(u8, name, "insts")) {
            std.debug.print(" .{{ .op = .{s}, .x = {d}, .y = {d} }},", .{ @tagName(item.op), item.x, item.y });
        } else if (comptime std.mem.eql(u8, name, "classes")) {
            std.debug.print(" .{{ .first = {d}, .count = {d}, .negated = {d} }},", .{ item.first, item.count, item.negated });
        } else if (comptime std.mem.eql(u8, name, "ranges")) {
            std.debug.print(" .{{ .lo = {d}, .hi = {d} }},", .{ item.lo, item.hi });
        } else if (comptime std.mem.eql(u8, name, "subs")) {
            std.debug.print(" .{{ .start = {d}, .end = {d}, .kind = .{s}, .width = {d} }},", .{ item.start, item.end, @tagName(item.kind), item.width });
        } else if (comptime std.mem.eql(u8, name, "fast_repeats")) {
            std.debug.print(" .{{ .start = {d}, .end = {d}, .atom_x = {d}, .atom_y = {d}, .min = {d}, .max_plus1 = {d}, .atom_kind = .{s}, .greedy = {d} }},", .{ item.start, item.end, item.atom_x, item.atom_y, item.min, item.max_plus1, @tagName(item.atom_kind), item.greedy });
        } else if (comptime std.mem.eql(u8, name, "names")) {
            std.debug.print(" .{{ .offset = {d}, .len = {d}, .group = {d} }},", .{ item.offset, item.len, item.group });
        }
    }
    std.debug.print("\n    }},\n", .{});
}
