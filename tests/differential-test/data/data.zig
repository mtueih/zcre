//! Aggregate entry point for the harness's data files.
//!
//! `src/` and `tools/` are separate Zig modules, and a module may only import
//! files inside its own root directory — neither can reach `../data/` on its
//! own. This file is the module root they import (`@import("data")`), which
//! re-exports the three tables so every consumer sees the same definitions.
//!
//! The files themselves stay split by concern:
//!   patterns.zig       — the case catalog under test (no presentation text)
//!   labels.zig         — English category names + per-case syntax labels
//!   labels.zh-CN.zig   — the same two tables in Chinese

pub const patterns = @import("patterns.zig");
pub const labels_en = @import("labels.zig");
pub const labels_zh = @import("labels.zh-CN.zig");
