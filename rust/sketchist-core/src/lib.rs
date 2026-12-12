//! sketchist-core — the Rust heart of Sketchist (ARCHITECTURE_PLAN.md §3).
//!
//! M1 ships the input layer (SPEC §2.2/§3 + lab stats). Later milestones add
//! raster (`TileGrid`, dabs, flood fill), selection, geometry, history and the
//! document state. Determinism contract: brush math and lab stats are golden
//! tested against the TypeScript reference (SPEC §11).
pub mod input;
pub mod raster;
pub mod cells;
pub mod lettering;
pub mod selection;
