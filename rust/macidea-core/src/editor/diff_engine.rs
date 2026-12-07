//! Deterministic Histogram line diff, similarity line pairing, and multi-span
//! intraline word diff owned by Rust Core.
//!
//! Backed by `imara-diff` (Histogram algorithm with slider post-processing) for
//! line-level diffing without quadratic blow-up and `similar` for bounded
//! similarity scoring and multi-span intraline token diffs. Both the Git diff
//! parser and the `editor.compute_diff` command share this engine so side-by-side
//! diffs render consistently regardless of source.

use imara_diff::{Algorithm as ImaraAlgorithm, Diff as ImaraDiff, InternedInput, TokenSource};
use serde::{Deserialize, Serialize};
use similar::{Algorithm as SimilarAlgorithm, DiffOp, TextDiff};

/// Maximum `removed.len() * added.len()` DP cell product aligned by content
/// similarity before falling back to positional pairing.
pub(crate) const MAX_ALIGNMENT_CELLS: usize = 4_096;

/// Minimum sequence similarity in `[0, 1]` required for a removed and added
/// line inside a multi-line hunk to pair as a modification rather than staying
/// separate deletion and insertion rows.
pub(crate) const MIN_PAIR_SIMILARITY: f32 = 0.5;

/// Default per-side line ceiling for `editor.compute_diff` before output is
/// gracefully bounded and flagged as truncated.
pub(crate) const DEFAULT_MAX_DIFF_LINES: usize = 200_000;

/// Maximum UTF-8 byte length per line for token-level intraline diffing before
/// falling back to linear-time prefix/suffix trimming.
const MAX_INTRALINE_BYTES: usize = 8_192;

/// Maximum token count per line for `similar` Patience intraline diffing before
/// falling back to linear-time token prefix/suffix trimming.
const MAX_INTRALINE_TOKENS: usize = 1_024;

/// Maximum character count per trimmed line for exact character-level
/// similarity via `similar::TextDiff::diff_chars`. Longer lines use
/// deterministic bounded chunk slicing so minified multi-kilobyte lines remain
/// fast without truncating their tails.
const SIMILARITY_CHAR_LIMIT: usize = 1_024;

/// Maximum deterministic chunk count per line when scoring lines longer than
/// `SIMILARITY_CHAR_LIMIT`.
const MAX_SIMILARITY_CHUNKS: usize = 256;

fn default_true() -> bool {
    true
}

/// Request payload for `editor.compute_diff`.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EditorComputeDiffRequest {
    /// Complete UTF-8 text of the left (original) version.
    pub old_text: String,
    /// Complete UTF-8 text of the right (modified) version.
    pub new_text: String,
    /// When true (the default), compute multi-span intraline word change ranges
    /// on paired `"changed"` rows.
    #[serde(default = "default_true")]
    pub include_intraline: bool,
    /// Optional per-side line cap before truncating very large inputs. Defaults
    /// to `200_000` lines per side.
    #[serde(default)]
    pub max_lines: Option<usize>,
}

/// Half-open UTF-16 code unit range `[start, end)` marking one changed
/// intraline token span inside a line.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IntralineRange {
    /// Inclusive start offset in UTF-16 code units.
    pub start: usize,
    /// Exclusive end offset in UTF-16 code units.
    pub end: usize,
}

/// One aligned side-by-side diff row returned by `editor.compute_diff`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ComputedDiffRow {
    /// One-based line number in `old_text`, or `None` for pure additions.
    pub old_line: Option<usize>,
    /// One-based line number in `new_text`, or `None` for pure removals.
    pub new_line: Option<usize>,
    /// Line text on the left side (without line terminator), if present.
    pub left: Option<String>,
    /// Line text on the right side (without line terminator), if present.
    pub right: Option<String>,
    /// Row classification: `"context"`, `"changed"`, `"addition"`, `"removal"`,
    /// or `"information"`.
    pub kind: String,
    /// Stable hunk identifier (`"hunk-1"`, ...) for change rows, or `None` for
    /// context and information rows.
    pub hunk_id: Option<String>,
    /// Changed UTF-16 token spans inside `left` for `"changed"` rows.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub left_changes: Vec<IntralineRange>,
    /// Changed UTF-16 token spans inside `right` for `"changed"` rows.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub right_changes: Vec<IntralineRange>,
}

/// Metadata summarizing one contiguous Histogram diff hunk.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ComputedDiffHunk {
    /// Stable hunk identifier matching `ComputedDiffRow::hunk_id`.
    pub id: String,
    /// One-based starting line number in `old_text` (or insertion anchor when
    /// `old_count == 0`).
    pub old_start: usize,
    /// Number of removed/changed lines from `old_text` in this hunk.
    pub old_count: usize,
    /// One-based starting line number in `new_text` (or deletion anchor when
    /// `new_count == 0`).
    pub new_start: usize,
    /// Number of added/changed lines from `new_text` in this hunk.
    pub new_count: usize,
    /// Zero-based starting index of this hunk's rows inside
    /// `EditorComputeDiffResponse::rows`.
    pub row_start: usize,
    /// Number of rows belonging to this hunk.
    pub row_count: usize,
}

/// Response payload returned by `editor.compute_diff`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EditorComputeDiffResponse {
    /// Aligned side-by-side diff rows in document order.
    pub rows: Vec<ComputedDiffRow>,
    /// Ordered hunk summaries covering all changed regions.
    pub hunks: Vec<ComputedDiffHunk>,
    /// True when either input exceeded the configured line budget and trailing
    /// lines were omitted.
    pub truncated: bool,
}

/// One paired line modification submitted to `editor.compute_intraline_batch`.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IntralineLinePairRequest {
    /// Original line text on the left side.
    pub old_line: String,
    /// Modified line text on the right side.
    pub new_line: String,
}

/// Request payload for `editor.compute_intraline_batch`.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EditorComputeIntralineBatchRequest {
    /// Ordered line pairs whose changed UTF-16 word spans should be computed.
    pub pairs: Vec<IntralineLinePairRequest>,
}

/// Intraline UTF-16 change ranges computed for one pair in a batch.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ComputedIntralinePairResult {
    /// Changed UTF-16 token spans inside `old_line`.
    pub left_changes: Vec<IntralineRange>,
    /// Changed UTF-16 token spans inside `new_line`.
    pub right_changes: Vec<IntralineRange>,
}

/// Response payload returned by `editor.compute_intraline_batch`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EditorComputeIntralineBatchResponse {
    /// Results aligned 1:1 with `EditorComputeIntralineBatchRequest::pairs`.
    pub results: Vec<ComputedIntralinePairResult>,
}

/// Computes multi-span UTF-16 intraline word change ranges for a batch of
/// paired lines in a single Rust Core round-trip.
pub(crate) fn compute_intraline_batch(
    request: EditorComputeIntralineBatchRequest,
) -> EditorComputeIntralineBatchResponse {
    let results = request
        .pairs
        .iter()
        .map(|pair| {
            let (left_changes, right_changes) =
                compute_intraline_changes(&pair.old_line, &pair.new_line);
            ComputedIntralinePairResult {
                left_changes,
                right_changes,
            }
        })
        .collect();
    EditorComputeIntralineBatchResponse { results }
}

/// Adapter letting `imara-diff` intern pre-split line slices directly without
/// re-scanning newlines or allocating copies.
struct LineSliceSource<'a>(&'a [&'a str]);

impl<'a> TokenSource for LineSliceSource<'a> {
    type Token = &'a str;
    type Tokenizer = std::iter::Copied<std::slice::Iter<'a, &'a str>>;

    fn tokenize(&self) -> Self::Tokenizer {
        self.0.iter().copied()
    }

    fn estimate_tokens(&self) -> u32 {
        u32::try_from(self.0.len()).unwrap_or(u32::MAX)
    }
}

/// One tokenized slice of a line paired with its half-open UTF-16 span.
struct IntralineToken<'a> {
    text: &'a str,
    utf16_start: usize,
    utf16_end: usize,
}

/// Computes a side-by-side Histogram diff with similarity-aligned modification
/// rows and optional multi-span intraline word ranges.
pub(crate) fn compute_diff(request: EditorComputeDiffRequest) -> EditorComputeDiffResponse {
    let max_lines = request.max_lines.unwrap_or(DEFAULT_MAX_DIFF_LINES).max(1);
    let (old_lines, old_truncated) = split_lines_capped(&request.old_text, max_lines);
    let (new_lines, new_truncated) = split_lines_capped(&request.new_text, max_lines);
    let truncated = old_truncated || new_truncated;

    let input = InternedInput::new(LineSliceSource(&old_lines), LineSliceSource(&new_lines));
    let mut diff = ImaraDiff::compute(ImaraAlgorithm::Histogram, &input);
    // Shift hunk boundaries onto clean blank-line or block delimiters, matching
    // `git diff --histogram` slider heuristics.
    diff.postprocess_lines(&input);

    let mut rows = Vec::with_capacity(old_lines.len().max(new_lines.len()));
    let mut hunks = Vec::new();
    let mut old_cursor = 0usize;
    let mut new_cursor = 0usize;
    let mut hunk_index = 0usize;

    for hunk in diff.hunks() {
        let before_start = hunk.before.start as usize;
        let before_end = hunk.before.end as usize;
        let after_start = hunk.after.start as usize;
        let after_end = hunk.after.end as usize;

        while old_cursor < before_start && new_cursor < after_start {
            let line = old_lines[old_cursor].to_string();
            rows.push(ComputedDiffRow {
                old_line: Some(old_cursor + 1),
                new_line: Some(new_cursor + 1),
                left: Some(line.clone()),
                right: Some(line),
                kind: "context".to_string(),
                hunk_id: None,
                left_changes: Vec::new(),
                right_changes: Vec::new(),
            });
            old_cursor += 1;
            new_cursor += 1;
        }

        hunk_index += 1;
        let hunk_id = format!("hunk-{hunk_index}");
        let row_start = rows.len();
        let removed_slice = &old_lines[before_start..before_end];
        let added_slice = &new_lines[after_start..after_end];

        for (left_idx, right_idx) in pair_line_slices(removed_slice, added_slice) {
            match (left_idx, right_idx) {
                (Some(r), Some(a)) => {
                    let left_text = removed_slice[r];
                    let right_text = added_slice[a];
                    let (left_changes, right_changes) = if request.include_intraline {
                        compute_intraline_changes(left_text, right_text)
                    } else {
                        (Vec::new(), Vec::new())
                    };
                    rows.push(ComputedDiffRow {
                        old_line: Some(before_start + r + 1),
                        new_line: Some(after_start + a + 1),
                        left: Some(left_text.to_string()),
                        right: Some(right_text.to_string()),
                        kind: "changed".to_string(),
                        hunk_id: Some(hunk_id.clone()),
                        left_changes,
                        right_changes,
                    });
                }
                (Some(r), None) => {
                    rows.push(ComputedDiffRow {
                        old_line: Some(before_start + r + 1),
                        new_line: None,
                        left: Some(removed_slice[r].to_string()),
                        right: None,
                        kind: "removal".to_string(),
                        hunk_id: Some(hunk_id.clone()),
                        left_changes: Vec::new(),
                        right_changes: Vec::new(),
                    });
                }
                (None, Some(a)) => {
                    rows.push(ComputedDiffRow {
                        old_line: None,
                        new_line: Some(after_start + a + 1),
                        left: None,
                        right: Some(added_slice[a].to_string()),
                        kind: "addition".to_string(),
                        hunk_id: Some(hunk_id.clone()),
                        left_changes: Vec::new(),
                        right_changes: Vec::new(),
                    });
                }
                (None, None) => {}
            }
        }

        let old_count = before_end - before_start;
        let new_count = after_end - after_start;
        hunks.push(ComputedDiffHunk {
            id: hunk_id,
            old_start: if old_count > 0 {
                before_start + 1
            } else {
                before_start
            },
            old_count,
            new_start: if new_count > 0 {
                after_start + 1
            } else {
                after_start
            },
            new_count,
            row_start,
            row_count: rows.len() - row_start,
        });

        old_cursor = before_end;
        new_cursor = after_end;
    }

    while old_cursor < old_lines.len() && new_cursor < new_lines.len() {
        let line = old_lines[old_cursor].to_string();
        rows.push(ComputedDiffRow {
            old_line: Some(old_cursor + 1),
            new_line: Some(new_cursor + 1),
            left: Some(line.clone()),
            right: Some(line),
            kind: "context".to_string(),
            hunk_id: None,
            left_changes: Vec::new(),
            right_changes: Vec::new(),
        });
        old_cursor += 1;
        new_cursor += 1;
    }

    if truncated {
        let notice = format!("Diff output truncated after {max_lines} lines");
        rows.push(ComputedDiffRow {
            old_line: None,
            new_line: None,
            left: Some(notice.clone()),
            right: Some(notice),
            kind: "information".to_string(),
            hunk_id: None,
            left_changes: Vec::new(),
            right_changes: Vec::new(),
        });
    }

    EditorComputeDiffResponse {
        rows,
        hunks,
        truncated,
    }
}

/// Computes multi-span intraline word/token change ranges in UTF-16 code units
/// for a paired `(old_line, new_line)` modification.
///
/// Unlike a single common-prefix/suffix strip, editing two separate words on
/// the same line yields two disjoint ranges on each side while leaving the
/// unchanged code between them unhighlighted.
pub(crate) fn compute_intraline_changes(
    old_line: &str,
    new_line: &str,
) -> (Vec<IntralineRange>, Vec<IntralineRange>) {
    if old_line == new_line {
        return (Vec::new(), Vec::new());
    }
    if old_line.is_empty() {
        let len = new_line.encode_utf16().count();
        return (Vec::new(), vec![IntralineRange { start: 0, end: len }]);
    }
    if new_line.is_empty() {
        let len = old_line.encode_utf16().count();
        return (vec![IntralineRange { start: 0, end: len }], Vec::new());
    }
    if old_line.len() > MAX_INTRALINE_BYTES || new_line.len() > MAX_INTRALINE_BYTES {
        return linear_prefix_suffix_ranges(old_line, new_line);
    }

    let old_tokens = tokenize_intraline(old_line);
    let new_tokens = tokenize_intraline(new_line);
    if old_tokens.len() > MAX_INTRALINE_TOKENS || new_tokens.len() > MAX_INTRALINE_TOKENS {
        return linear_token_prefix_suffix_ranges(&old_tokens, &new_tokens);
    }

    let old_slices: Vec<&str> = old_tokens.iter().map(|token| token.text).collect();
    let new_slices: Vec<&str> = new_tokens.iter().map(|token| token.text).collect();

    let diff = TextDiff::configure()
        .algorithm(SimilarAlgorithm::Patience)
        .diff_slices(&old_slices, &new_slices);

    let mut left_ranges: Vec<IntralineRange> = Vec::new();
    let mut right_ranges: Vec<IntralineRange> = Vec::new();

    for op in diff.ops() {
        match *op {
            DiffOp::Equal { .. } => {}
            DiffOp::Delete {
                old_index, old_len, ..
            } => {
                if old_len > 0 {
                    push_coalesced_range(
                        &mut left_ranges,
                        IntralineRange {
                            start: old_tokens[old_index].utf16_start,
                            end: old_tokens[old_index + old_len - 1].utf16_end,
                        },
                    );
                }
            }
            DiffOp::Insert {
                new_index, new_len, ..
            } => {
                if new_len > 0 {
                    push_coalesced_range(
                        &mut right_ranges,
                        IntralineRange {
                            start: new_tokens[new_index].utf16_start,
                            end: new_tokens[new_index + new_len - 1].utf16_end,
                        },
                    );
                }
            }
            DiffOp::Replace {
                old_index,
                old_len,
                new_index,
                new_len,
            } => {
                if old_len > 0 {
                    push_coalesced_range(
                        &mut left_ranges,
                        IntralineRange {
                            start: old_tokens[old_index].utf16_start,
                            end: old_tokens[old_index + old_len - 1].utf16_end,
                        },
                    );
                }
                if new_len > 0 {
                    push_coalesced_range(
                        &mut right_ranges,
                        IntralineRange {
                            start: new_tokens[new_index].utf16_start,
                            end: new_tokens[new_index + new_len - 1].utf16_end,
                        },
                    );
                }
            }
        }
    }

    (left_ranges, right_ranges)
}

/// Computes a deterministic similarity score in `[0.0, 1.0]` between two lines
/// after trimming leading/trailing whitespace, powered by `similar::TextDiff`.
///
/// Reindented lines score `1.0`. Lines longer than `SIMILARITY_CHAR_LIMIT`
/// characters are deterministically sliced into bounded fixed-width character
/// chunks so full-line similarity stays fast without truncating line tails.
pub(crate) fn line_similarity(left: &str, right: &str) -> f32 {
    let left_trimmed = left.trim();
    let right_trimmed = right.trim();
    if left_trimmed == right_trimmed {
        return 1.0;
    }
    if left_trimmed.is_empty() || right_trimmed.is_empty() {
        return 0.0;
    }

    let left_chars = left_trimmed.chars().count();
    let right_chars = right_trimmed.chars().count();
    if left_chars <= SIMILARITY_CHAR_LIMIT && right_chars <= SIMILARITY_CHAR_LIMIT {
        return TextDiff::configure()
            .algorithm(SimilarAlgorithm::Myers)
            .diff_chars(left_trimmed, right_trimmed)
            .ratio();
    }

    // Deterministically bucket very long lines into at most MAX_SIMILARITY_CHUNKS
    // slices per side so Myers runs in microseconds while still inspecting the
    // entire line (preventing prefix-only false matches after 512 chars).
    let max_chars = left_chars.max(right_chars);
    let chunk_chars = max_chars.div_ceil(MAX_SIMILARITY_CHUNKS).max(4);
    let left_chunks = slice_into_char_chunks(left_trimmed, chunk_chars);
    let right_chunks = slice_into_char_chunks(right_trimmed, chunk_chars);
    TextDiff::configure()
        .algorithm(SimilarAlgorithm::Myers)
        .diff_slices(&left_chunks, &right_chunks)
        .ratio()
}

/// Aligns a block of removed lines against a block of added lines by content
/// similarity while preserving monotonic line numbers (no crossing matches).
///
/// A lone removal against a lone addition always pairs as a modification so
/// single-line edits are never split into separate delete + insert rows. Blocks
/// exceeding `MAX_ALIGNMENT_CELLS` fall back to positional pairing.
pub(crate) fn pair_line_slices(
    removed: &[&str],
    added: &[&str],
) -> Vec<(Option<usize>, Option<usize>)> {
    let rows = removed.len();
    let columns = added.len();

    if rows == 1 && columns == 1 {
        return vec![(Some(0), Some(0))];
    }

    if rows == 0 || columns == 0 || rows * columns > MAX_ALIGNMENT_CELLS {
        return (0..rows.max(columns))
            .map(|index| {
                (
                    if index < rows { Some(index) } else { None },
                    if index < columns { Some(index) } else { None },
                )
            })
            .collect();
    }

    let mut similarities = vec![0f32; rows * columns];
    // score[i][j] = best total similarity aligning removed[i..] with added[j..].
    let mut score = vec![vec![0f32; columns + 1]; rows + 1];
    for i in (0..rows).rev() {
        for j in (0..columns).rev() {
            let best_skip = score[i + 1][j].max(score[i][j + 1]);
            let similarity = line_similarity(removed[i], added[j]);
            similarities[i * columns + j] = similarity;
            let paired = if similarity >= MIN_PAIR_SIMILARITY {
                similarity + score[i + 1][j + 1]
            } else {
                f32::NEG_INFINITY
            };
            score[i][j] = paired.max(best_skip);
        }
    }

    let mut pairs = Vec::with_capacity(rows.max(columns));
    let (mut i, mut j) = (0usize, 0usize);
    while i < rows && j < columns {
        let similarity = similarities[i * columns + j];
        let paired = if similarity >= MIN_PAIR_SIMILARITY {
            similarity + score[i + 1][j + 1]
        } else {
            f32::NEG_INFINITY
        };

        if paired >= score[i + 1][j] && paired >= score[i][j + 1] {
            pairs.push((Some(i), Some(j)));
            i += 1;
            j += 1;
        } else if score[i + 1][j] >= score[i][j + 1] {
            pairs.push((Some(i), None));
            i += 1;
        } else {
            pairs.push((None, Some(j)));
            j += 1;
        }
    }
    while i < rows {
        pairs.push((Some(i), None));
        i += 1;
    }
    while j < columns {
        pairs.push((None, Some(j)));
        j += 1;
    }

    pairs
}

/// Collects at most `max_lines` line slices without scanning or allocating the
/// remainder of an oversized input, returning `(lines, was_truncated)`.
fn split_lines_capped(text: &str, max_lines: usize) -> (Vec<&str>, bool) {
    if text.is_empty() {
        return (Vec::new(), false);
    }
    let mut iter = text.lines();
    let mut lines = Vec::new();
    for line in (&mut iter).take(max_lines) {
        lines.push(line);
    }
    let truncated = iter.next().is_some();
    (lines, truncated)
}

/// Tokenizes one line into identifier/word runs, whitespace runs, and single
/// punctuation/symbol tokens so intraline word diffs highlight changed code
/// tokens without bleeding across adjacent parentheses, commas, or operators.
fn tokenize_intraline(line: &str) -> Vec<IntralineToken<'_>> {
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Kind {
        Word,
        Whitespace,
        Symbol,
    }

    let mut tokens = Vec::new();
    let mut iter = line.char_indices().peekable();
    let mut utf16_offset = 0usize;

    while let Some(&(start_byte, first_char)) = iter.peek() {
        let kind = if first_char.is_alphanumeric() || first_char == '_' {
            Kind::Word
        } else if first_char.is_whitespace() {
            Kind::Whitespace
        } else {
            Kind::Symbol
        };

        let utf16_start = utf16_offset;
        let mut end_byte = start_byte;

        if kind == Kind::Symbol {
            iter.next();
            end_byte = start_byte + first_char.len_utf8();
            utf16_offset += first_char.len_utf16();
        } else {
            while let Some(&(byte_idx, ch)) = iter.peek() {
                let next_kind = if ch.is_alphanumeric() || ch == '_' {
                    Kind::Word
                } else if ch.is_whitespace() {
                    Kind::Whitespace
                } else {
                    Kind::Symbol
                };
                if next_kind != kind {
                    break;
                }
                iter.next();
                end_byte = byte_idx + ch.len_utf8();
                utf16_offset += ch.len_utf16();
            }
        }

        tokens.push(IntralineToken {
            text: &line[start_byte..end_byte],
            utf16_start,
            utf16_end: utf16_offset,
        });
    }

    tokens
}

fn push_coalesced_range(ranges: &mut Vec<IntralineRange>, next: IntralineRange) {
    if next.start >= next.end {
        return;
    }
    if let Some(last) = ranges.last_mut() {
        if last.end >= next.start {
            last.end = last.end.max(next.end);
            return;
        }
    }
    ranges.push(next);
}

fn linear_token_prefix_suffix_ranges(
    old_tokens: &[IntralineToken<'_>],
    new_tokens: &[IntralineToken<'_>],
) -> (Vec<IntralineRange>, Vec<IntralineRange>) {
    let mut prefix = 0usize;
    let shared = old_tokens.len().min(new_tokens.len());
    while prefix < shared && old_tokens[prefix].text == new_tokens[prefix].text {
        prefix += 1;
    }
    let mut suffix = 0usize;
    while suffix < shared - prefix
        && old_tokens[old_tokens.len() - 1 - suffix].text
            == new_tokens[new_tokens.len() - 1 - suffix].text
    {
        suffix += 1;
    }
    let old_end = old_tokens.len() - suffix;
    let new_end = new_tokens.len() - suffix;

    let left = if prefix < old_end {
        vec![IntralineRange {
            start: old_tokens[prefix].utf16_start,
            end: old_tokens[old_end - 1].utf16_end,
        }]
    } else {
        Vec::new()
    };
    let right = if prefix < new_end {
        vec![IntralineRange {
            start: new_tokens[prefix].utf16_start,
            end: new_tokens[new_end - 1].utf16_end,
        }]
    } else {
        Vec::new()
    };
    (left, right)
}

fn linear_prefix_suffix_ranges(
    old_line: &str,
    new_line: &str,
) -> (Vec<IntralineRange>, Vec<IntralineRange>) {
    let old_chars: Vec<char> = old_line.chars().collect();
    let new_chars: Vec<char> = new_line.chars().collect();
    let mut prefix = 0usize;
    let shared = old_chars.len().min(new_chars.len());
    while prefix < shared && old_chars[prefix] == new_chars[prefix] {
        prefix += 1;
    }
    let mut suffix = 0usize;
    while suffix < shared - prefix
        && old_chars[old_chars.len() - 1 - suffix] == new_chars[new_chars.len() - 1 - suffix]
    {
        suffix += 1;
    }

    let prefix_utf16: usize = old_chars[..prefix].iter().map(|ch| ch.len_utf16()).sum();
    let old_end_utf16: usize = old_chars[..old_chars.len() - suffix]
        .iter()
        .map(|ch| ch.len_utf16())
        .sum();
    let new_end_utf16: usize = new_chars[..new_chars.len() - suffix]
        .iter()
        .map(|ch| ch.len_utf16())
        .sum();

    let left = if prefix_utf16 < old_end_utf16 {
        vec![IntralineRange {
            start: prefix_utf16,
            end: old_end_utf16,
        }]
    } else {
        Vec::new()
    };
    let right = if prefix_utf16 < new_end_utf16 {
        vec![IntralineRange {
            start: prefix_utf16,
            end: new_end_utf16,
        }]
    } else {
        Vec::new()
    };
    (left, right)
}

fn slice_into_char_chunks(text: &str, chunk_chars: usize) -> Vec<&str> {
    let mut chunks = Vec::new();
    let mut chunk_start = 0usize;
    let mut count = 0usize;
    for (byte_idx, _) in text.char_indices() {
        if count == chunk_chars {
            chunks.push(&text[chunk_start..byte_idx]);
            chunk_start = byte_idx;
            count = 0;
        }
        count += 1;
    }
    if chunk_start < text.len() {
        chunks.push(&text[chunk_start..]);
    }
    chunks
}

#[cfg(test)]
mod tests {
    use super::{
        compute_diff, compute_intraline_changes, line_similarity, pair_line_slices,
        EditorComputeDiffRequest, IntralineRange,
    };

    fn slice_utf16(text: &str, range: IntralineRange) -> String {
        let units: Vec<u16> = text.encode_utf16().collect();
        String::from_utf16(&units[range.start..range.end]).expect("valid UTF-16 slice")
    }

    #[test]
    fn multi_span_intraline_highlights_two_independent_edits_without_middle_bleed() {
        let old = "let result = compute(alpha, beta);";
        let new = "let output = compute(alpha, gamma);";

        let (left, right) = compute_intraline_changes(old, new);
        assert_eq!(left.len(), 2, "expected 2 disjoint left spans: {left:?}");
        assert_eq!(right.len(), 2, "expected 2 disjoint right spans: {right:?}");
        assert_eq!(slice_utf16(old, left[0]), "result");
        assert_eq!(slice_utf16(old, left[1]), "beta");
        assert_eq!(slice_utf16(new, right[0]), "output");
        assert_eq!(slice_utf16(new, right[1]), "gamma");
    }

    #[test]
    fn intraline_offsets_are_exact_utf16_with_surrogate_pairs_and_cjk() {
        let old = "let label = \"🚀 你好 alpha\";";
        let new = "let label = \"🚀 世界 beta\";";

        let (left, right) = compute_intraline_changes(old, new);
        assert_eq!(left.len(), 2);
        assert_eq!(right.len(), 2);
        assert_eq!(slice_utf16(old, left[0]), "你好");
        assert_eq!(slice_utf16(old, left[1]), "alpha");
        assert_eq!(slice_utf16(new, right[0]), "世界");
        assert_eq!(slice_utf16(new, right[1]), "beta");
    }

    #[test]
    fn histogram_diff_exceeds_ten_thousand_line_ceiling_deterministically() {
        // Verify Histogram diff handles 15,000 lines cleanly without truncation
        // or quadratic slowdown (lifting the old 10k-line ceiling).
        let mut old_lines: Vec<String> = (1..=15_000)
            .map(|i| format!("let line_{i} = {i};"))
            .collect();
        let mut new_lines = old_lines.clone();
        new_lines[7_500] = "let line_7501 = 99999;".to_string();
        new_lines.insert(12_000, "// inserted line".to_string());

        let old_text = old_lines.join("\n");
        let new_text = new_lines.join("\n");
        old_lines.clear();

        let response = compute_diff(EditorComputeDiffRequest {
            old_text,
            new_text,
            include_intraline: true,
            max_lines: None,
        });

        assert!(!response.truncated);
        assert_eq!(response.hunks.len(), 2);
        let changed = response
            .rows
            .iter()
            .find(|row| row.kind == "changed")
            .expect("expected one changed row");
        assert_eq!(changed.old_line, Some(7_501));
        assert_eq!(changed.new_line, Some(7_501));
        assert_eq!(changed.left_changes.len(), 1);
        assert_eq!(changed.right_changes.len(), 1);
        assert_eq!(
            slice_utf16(changed.left.as_deref().unwrap(), changed.left_changes[0]),
            "7501"
        );
        assert_eq!(
            slice_utf16(changed.right.as_deref().unwrap(), changed.right_changes[0]),
            "99999"
        );
    }

    #[test]
    fn compute_diff_gracefully_truncates_when_exceeding_max_lines() {
        let old_text = (0..25)
            .map(|i| format!("old {i}"))
            .collect::<Vec<_>>()
            .join("\n");
        let new_text = (0..25)
            .map(|i| format!("new {i}"))
            .collect::<Vec<_>>()
            .join("\n");

        let response = compute_diff(EditorComputeDiffRequest {
            old_text,
            new_text,
            include_intraline: false,
            max_lines: Some(10),
        });

        assert!(response.truncated);
        assert_eq!(
            response.rows.last().map(|r| r.kind.as_str()),
            Some("information")
        );
    }

    #[test]
    fn pair_line_slices_aligns_similar_lines_and_preserves_order() {
        let removed = ["let total = compute(a, b);"];
        let added = ["// recompute total", "let total = compute(a, b, c);"];
        assert_eq!(
            pair_line_slices(&removed, &added),
            vec![(None, Some(0)), (Some(0), Some(1))]
        );
        assert_eq!(line_similarity("  return 1;", "\treturn 1;"), 1.0);
        assert_eq!(line_similarity("abc", ""), 0.0);
    }

    #[test]
    fn intraline_handles_pure_insert_delete_and_oversized_line_fallback() {
        let (left_ins, right_ins) =
            compute_intraline_changes("let value = 10;", "let value = 10 + extra;");
        assert!(left_ins.is_empty());
        assert_eq!(right_ins.len(), 1);
        assert_eq!(
            slice_utf16("let value = 10 + extra;", right_ins[0]),
            " + extra"
        );

        let (left_del, right_del) =
            compute_intraline_changes("let value = 10 + extra;", "let value = 10;");
        assert!(right_del.is_empty());
        assert_eq!(left_del.len(), 1);
        assert_eq!(
            slice_utf16("let value = 10 + extra;", left_del[0]),
            " + extra"
        );

        // Oversized single lines (> 8192 bytes) fall back cleanly without panic.
        let prefix = "a".repeat(5_000);
        let suffix = "z".repeat(4_000);
        let big_old = format!("{prefix}OLD{suffix}");
        let big_new = format!("{prefix}NEW{suffix}");
        let (big_left, big_right) = compute_intraline_changes(&big_old, &big_new);
        assert_eq!(
            big_left,
            vec![IntralineRange {
                start: 5_000,
                end: 5_003
            }]
        );
        assert_eq!(
            big_right,
            vec![IntralineRange {
                start: 5_000,
                end: 5_003
            }]
        );
    }

    #[test]
    fn execute_json_dispatches_editor_compute_diff_and_rejects_invalid_payload() {
        let request = serde_json::json!({
            "id": "diff-1",
            "version": 1,
            "command": "editor.compute_diff",
            "payload": {
                "oldText": "fn main() {\n    let alpha = run(one, two);\n}\n",
                "newText": "fn main() {\n    let beta = run(one, three);\n}\n",
                "includeIntraline": true
            }
        });
        let raw = crate::execute_json(&request.to_string());
        let parsed: serde_json::Value =
            serde_json::from_str(&raw).expect("response must be valid JSON");
        assert_eq!(parsed["ok"], true);
        let data = &parsed["data"];
        assert_eq!(data["truncated"], false);
        assert_eq!(data["hunks"].as_array().map(Vec::len), Some(1));
        let rows = data["rows"].as_array().expect("rows array");
        let changed = rows
            .iter()
            .find(|r| r["kind"] == "changed")
            .expect("changed row");
        assert_eq!(changed["leftChanges"].as_array().map(Vec::len), Some(2));
        assert_eq!(changed["rightChanges"].as_array().map(Vec::len), Some(2));

        let bad_request = serde_json::json!({
            "id": "diff-bad",
            "version": 1,
            "command": "editor.compute_diff",
            "payload": { "oldText": "missing newText" }
        });
        let bad_raw = crate::execute_json(&bad_request.to_string());
        let bad_parsed: serde_json::Value =
            serde_json::from_str(&bad_raw).expect("error response must be valid JSON");
        assert_eq!(bad_parsed["ok"], false);
        assert_eq!(bad_parsed["error"]["code"], "invalid_request");

        let batch_request = serde_json::json!({
            "id": "batch-1",
            "version": 1,
            "command": "editor.compute_intraline_batch",
            "payload": {
                "pairs": [
                    { "oldLine": "let a = foo(1, 2);", "newLine": "let b = foo(1, 3);" },
                    { "oldLine": "same", "newLine": "same" }
                ]
            }
        });
        let batch_raw = crate::execute_json(&batch_request.to_string());
        let batch_parsed: serde_json::Value =
            serde_json::from_str(&batch_raw).expect("batch response must be valid JSON");
        assert_eq!(batch_parsed["ok"], true);
        let results = batch_parsed["data"]["results"]
            .as_array()
            .expect("results array");
        assert_eq!(results.len(), 2);
        assert_eq!(results[0]["leftChanges"].as_array().map(Vec::len), Some(2));
        assert_eq!(results[0]["rightChanges"].as_array().map(Vec::len), Some(2));
        assert_eq!(results[1]["leftChanges"].as_array().map(Vec::len), Some(0));
        assert_eq!(results[1]["rightChanges"].as_array().map(Vec::len), Some(0));
    }
}
