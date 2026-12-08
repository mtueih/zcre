//! Compilation options and the flag set used while parsing a pattern.

const std = @import("std");

/// The line-ending convention recognized by `^`, `$`, `.`, `\N` and `#`
/// comments in extended mode.  The default follows PCRE2's usual build
/// default (LF); `(*CR)`, `(*LF)`, `(*CRLF)`, `(*ANYCRLF)`, `(*ANY)` and
/// `(*NUL)` at the start of a pattern override it.
pub const Newline = enum(u8) {
    cr,
    lf,
    crlf,
    anycrlf,
    any,
    nul,
};

/// The action a callout callback returns.
pub const CalloutAction = enum {
    /// Continue matching.
    keep_going,
    /// Abort the match attempt from this callout.
    fail,
};

/// The signature of a user-supplied callout callback.
///
/// `callout_number` is the integer from `(?C123)` (zero for `(?C)` and
/// `(?C"name")`).  `callout_name` is the name string from `(?C"name")`,
/// or empty for numeric / bare callouts.  `input`, `match_start` and
/// `current_pos` describe the subject position at the callout.
///
/// A callout callback can only be attached to a `RuntimeRegex`; the
/// comptime path (`zcre.regex`) does not support callouts (functions
/// cannot be invoked at comptime).
pub const CalloutCallback = *const fn (
    callout_number: u32,
    callout_name: []const u8,
    input: []const u8,
    match_start: usize,
    current_pos: usize,
) CalloutAction;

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
    /// Like `extended`, and additionally ignore unescaped spaces and tabs
    /// inside character classes.  Equivalent to `(?xx)`.  Unsetting either
    /// extended option cancels both, like PCRE2.
    extended_more: bool = false,
    /// Quantifiers are lazy by default; `?` after a quantifier makes it
    /// greedy.  Equivalent to `(?U)`.
    ungreedy: bool = false,
    /// Plain `(...)` groups do not capture.  Equivalent to `(?n)`.
    no_auto_capture: bool = false,
    /// Allow duplicate capture group names.  Equivalent to `(?J)` or the
    /// `PCRE2_DUPNAMES` option.
    dup_names: bool = false,
    /// Line-ending convention for `^`, `$`, `.`, `\N` and `#` comments.
    newline: Newline = .lf,
    /// Restrict `\R` to CR, LF and CRLF (the `(*BSR_ANYCRLF)` setting).
    /// By default `\R` matches any Unicode newline sequence.
    bsr_anycrlf: bool = false,
    /// Pattern and subject are UTF-8.  Equivalent to `(*UTF)` or the
    /// `PCRE2_UTF` option.  Unicode property escapes and `\X` require it.
    utf: bool = false,
    /// `\d`, `\w`, `\s`, `\b` use Unicode properties.  Equivalent to
    /// `(*UCP)` or the `PCRE2_UCP` option.
    ucp: bool = false,
    /// Reject patterns whose compiled program exceeds this many
    /// instructions.  This protects applications from hostile patterns
    /// such as `a{1000000000}`.  Zero means "use the engine default".
    max_instructions: u32 = 0,
    /// Callout callback invoked at every `(?C...)` position during
    /// backtracking.  Only supported in the runtime path; the comptime
    /// path (`zcre.regex`) silently ignores callouts.  When null,
    /// callouts are no-ops.
    callout: ?*const CalloutCallback = null,
};

/// The currently active inline flag set.
pub const Flags = struct {
    case_insensitive: bool = false,
    multiline: bool = false,
    dotall: bool = false,
    extended: bool = false,
    extended_more: bool = false,
    ungreedy: bool = false,
    no_auto_capture: bool = false,
    dup_names: bool = false,
    utf: bool = false,
    ucp: bool = false,

    pub fn fromOptions(options: Options) Flags {
        return .{
            .case_insensitive = options.case_insensitive,
            .multiline = options.multiline,
            .dotall = options.dotall,
            .extended = options.extended or options.extended_more,
            .extended_more = options.extended_more,
            .ungreedy = options.ungreedy,
            .no_auto_capture = options.no_auto_capture,
            .dup_names = options.dup_names,
            .utf = options.utf,
            .ucp = options.ucp,
        };
    }

    /// Set (or with `negate`, unset) one PCRE2 option letter.
    pub fn applyLetter(self: *Flags, letter: u8, negate: bool) bool {
        const value = !negate;
        switch (letter) {
            'i' => self.case_insensitive = value,
            'm' => self.multiline = value,
            's' => self.dotall = value,
            'x' => {
                // The two extended options are not independent: unsetting
                // either one cancels both.
                if (value) {
                    self.extended = true;
                } else {
                    self.extended = false;
                    self.extended_more = false;
                }
            },
            'n' => self.no_auto_capture = value,
            'J' => self.dup_names = value,
            'U' => self.ungreedy = value,
            else => return false,
        }
        return true;
    }
};

test "flags from options" {
    const f = Flags.fromOptions(.{ .case_insensitive = true, .multiline = true });
    try std.testing.expect(f.case_insensitive);
    try std.testing.expect(f.multiline);
    try std.testing.expect(!f.dotall);
}

test "unset extended cancels extended_more" {
    var f = Flags{ .extended = true, .extended_more = true };
    _ = f.applyLetter('x', true);
    try std.testing.expect(!f.extended);
    try std.testing.expect(!f.extended_more);
}
