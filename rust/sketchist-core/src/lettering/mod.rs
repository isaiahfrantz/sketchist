//! Lettering & top objects (balloons, text, presets) — port of
//! `objects/types.ts` + `objects/geometry.ts` + `lettering/presets.ts` (M5).
pub mod types;
pub mod geometry;
pub mod presets;
pub mod metrics;
pub mod render;

#[cfg(test)]
#[path = "lettering_tests.rs"]
mod tests;