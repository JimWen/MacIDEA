//! Deterministic editor text-transform commands owned by Rust Core.
//!
//! macOS applies returned UTF-16 replacements through its native text engine;
//! the JSON contract and fixtures remain independent of the presentation host.

pub(crate) mod diff_engine;
pub(crate) mod doc_handle;
pub(crate) mod fold_regions;
pub(crate) mod line_edit;
pub(crate) mod structured_data;
pub(crate) mod virtual_document;

pub(crate) use diff_engine::{compute_diff, compute_intraline_batch};
pub(crate) use fold_regions::fold_regions;
#[cfg(test)]
pub(crate) use fold_regions::EditorFoldRegionsRequest;
pub(crate) use line_edit::{line_comment_token, line_edit};
pub(crate) use structured_data::{
    inspect as structured_inspect, transform as structured_transform,
};

#[cfg(test)]
mod tests;
