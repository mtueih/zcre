//! Pattern validation tool — checks that every pattern in data/patterns.zig
//! either compiles with the pinned PCRE2 version or produces a known,
//! documented compile error (error-case data points).
//!
//! This is a maintenance-only auxiliary tool, not part of any test or
//! build flow. Run it manually after adding or modifying cases:
//!
//!     zig build pattern-validate
//!
//! It links directly against PCRE2 (no subprocess) and calls pcre2_compile
//! for each pattern. Inputs are irrelevant here — the only question is
//! whether PCRE2 accepts the pattern or rejects it with the expected error.

const std = @import("std");
const patterns = @import("data").patterns;

// PCRE2 headers, translated at build time (see build.zig; @cImport no
// longer exists as of Zig 0.17 — translate-c moved into the build system).
const pcre2 = @import("pcre2");

/// Patterns that PCRE2 itself rejects. These are valid differential-test
/// data points: both engines should produce a compile error. The validator
/// confirms the rejection and reports the error code for documentation.
const expected_errors = [_][]const u8{
    "[[.a.]]", // POSIX collating elements not supported (ERR113)
    "[[=a=]]", // POSIX equivalence classes not supported (ERR113)
    "\\u0041", // \u requires PCRE2_ALT_BSUX (ERR137)
    "\\U", // \U requires PCRE2_ALT_BSUX (ERR137)
    "\\F", // unsupported Perl escape (ERR137)
    "\\l", // unsupported Perl escape (ERR137)
    "\\L", // unsupported Perl escape (ERR137)
    "(*MARK)", // verb requires an argument (ERR66)
    "[\\B]", // \B not allowed in class (ERR107)
    "[\\N]", // \N not allowed in class (ERR107)
    "[\\A]", // \A not allowed in class (ERR107)
};

fn isExpectedError(pattern: []const u8) bool {
    for (expected_errors) |ep| {
        if (std.mem.eql(u8, pattern, ep)) return true;
    }
    return false;
}

pub fn main() !void {
    var fail_count: usize = 0;
    var expected_err_count: usize = 0;
    var total: usize = 0;

    for (patterns.groups) |group| {
        for (group) |case| {
            total += 1;
            var err_code: c_int = undefined;
            var err_offset: usize = undefined;

            const re = pcre2.pcre2_compile_8(
                case.pattern.ptr,
                case.pattern.len,
                0, // no options
                &err_code,
                &err_offset,
                null,
            );

            if (re != null) {
                pcre2.pcre2_code_free_8(re);
                if (isExpectedError(case.pattern)) {
                    std.debug.print("WARN {s}: expected compile error but compiled OK\n", .{case.pattern});
                }
                continue;
            }

            if (isExpectedError(case.pattern)) {
                expected_err_count += 1;
                var err_buf: [256]u8 = undefined;
                const msg_len = pcre2.pcre2_get_error_message_8(err_code, &err_buf, err_buf.len);
                const msg = if (msg_len > 0) err_buf[0..@intCast(msg_len)] else "unknown error";
                std.debug.print("OK   {s}: expected error {d}: {s}\n", .{ case.pattern, err_code, msg });
                continue;
            }

            fail_count += 1;
            // PCRE2 error messages are short (the longest is ~120 bytes); 256
            // is generous. pcre2_get_error_message returns PCRE2_ERROR_NOMEMORY
            // if the buffer is too small, which the <= 0 check covers.
            var err_buf: [256]u8 = undefined;
            const msg_len = pcre2.pcre2_get_error_message_8(err_code, &err_buf, err_buf.len);
            const msg = if (msg_len > 0) err_buf[0..@intCast(msg_len)] else "unknown error";
            std.debug.print("FAIL {s}: error {d} at offset {d}: {s}\n", .{ case.pattern, err_code, err_offset, msg });
        }
    }

    if (fail_count > 0) {
        std.debug.print("\n{d}/{d} patterns compile OK, {d} expected errors, {d} FAILED\n", .{
            total - fail_count - expected_err_count, total, expected_err_count, fail_count,
        });
        return error.ValidationFailed;
    }
    std.debug.print("{d}/{d} patterns compile OK ({d} expected errors)\n", .{
        total - expected_err_count, total, expected_err_count,
    });
}
