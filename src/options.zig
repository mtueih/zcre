//! Compilation options and the flag set used while parsing a pattern.

const std = @import("std");

/// Options that affect how a pattern is parsed and matched.
///
/// The defaults follow the usual PCRE/Perl conventions: case-sensitive,
/// `.` does not match a newline, `^`/`$` only anchor at the ends of the
/// subject, and whitespace in the pattern is significant.
pub const Options = struct {
    /// ASCII case-insensitive matching.  This is equivalent to the leading
    /// `(?i)` flag and can also be changed inline inside the pattern.
    case_insensitive: bool = false,
    /// `^` and `$` match at line boundaries.  Equivalent to `(?m)`.
    multiline: bool = false,
    /// `.` also matches `\n`.  Equivalent to `(?s)`.
    dotall: bool = false,
    /// Ignore unescaped whitespace and `#` comments outside character
    /// classes.  Equivalent to `(?x)`.
    extended: bool = false,
    /// Reject patterns whose compiled program exceeds this many
    /// instructions.  This protects applications from hostile patterns
    /// such as `a{1000000000}`.  Zero means "use the engine default".
    max_instructions: u32 = 0,
};

/// The currently active inline flag set.
pub const Flags = struct {
    case_insensitive: bool = false,
    multiline: bool = false,
    dotall: bool = false,
    extended: bool = false,

    pub fn fromOptions(options: Options) Flags {
        return .{
            .case_insensitive = options.case_insensitive,
            .multiline = options.multiline,
            .dotall = options.dotall,
            .extended = options.extended,
        };
    }
};

test "flags from options" {
    const f = Flags.fromOptions(.{ .case_insensitive = true, .multiline = true });
    try std.testing.expect(f.case_insensitive);
    try std.testing.expect(f.multiline);
    try std.testing.expect(!f.dotall);
}
