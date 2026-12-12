//! Cells (panels): model, geometry, border styles, repeat builder,
//! templates, clip rule. Port of `packages/engine/src/cells` (M3a); the TS
//! module stays the reference until M7 archival.
pub mod types;
pub mod geometry;
pub mod linestyles;
pub mod repeat;
pub mod templates;
pub mod clip;

#[cfg(test)]
mod tests;