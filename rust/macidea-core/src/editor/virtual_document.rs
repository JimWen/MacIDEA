//! Memory-mapped and rope-backed virtualized document engine for very large
//! text files (> 20 MiB up to multi-gigabyte logs and dumps).
//!
//! Files open in O(file_size) SIMD-accelerated newline scan via `memchr` with a
//! sparse line-offset table (1 checkpoint every 64 lines), enabling O(1)
//! viewport window reads without copying the document into Swift memory.
//! Editing upgrades the backing store lazily into a `ropey::Rope` on demand.

use std::collections::HashMap;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use memchr::{memchr_iter, memmem};
use memmap2::Mmap;
use ropey::Rope;
use serde::Serialize;

const SPARSE_LINE_STRIDE: usize = 64;
const BINARY_PROBE_BYTES: usize = 8 * 1024;
const MAX_VIRTUAL_FILE_BYTES: u64 = 2 * 1024 * 1024 * 1024; // 2 GiB safety cap

/// Summary returned when opening a virtualized document.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VirtualDocumentOpenInfo {
    /// Handle owned by the caller until [`close_document`] is invoked.
    pub handle: u64,
    /// Total file size in bytes.
    pub byte_length: u64,
    /// Total logical line count (at least 1 for empty files).
    pub line_count: u64,
    /// Longest line length observed in the sampled prefix/checkpoints.
    pub max_sampled_line_bytes: u64,
    /// Whether the file is currently backed by a read-only mapping.
    pub is_read_only: bool,
    /// True when the probed file header contains NUL bytes.
    pub is_binary: bool,
}

/// Window of decoded UTF-8 lines returned for viewport rendering.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VirtualDocumentLinesPage {
    /// Zero-based index of the first line in `lines`.
    pub start_line: u64,
    /// Total number of logical lines in the document.
    pub total_lines: u64,
    /// Clipped UTF-8 lines ready for display.
    pub lines: Vec<VirtualDocumentLine>,
}

/// Single rendered line slice with truncation metadata for very long lines.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VirtualDocumentLine {
    /// Zero-based logical line number.
    pub line_number: u64,
    /// Decoded line text without trailing CR/LF, clipped to `max_chars_per_line`.
    pub text: String,
    /// Total UTF-8 byte length of the full line before clipping.
    pub full_byte_length: u64,
    /// True when the line exceeded `max_chars_per_line`.
    pub truncated: bool,
}

/// One streaming match returned by [`find_in_document`].
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VirtualDocumentFindMatch {
    /// Zero-based byte offset of the match from the start of the document.
    pub byte_offset: u64,
    /// Zero-based logical line number containing the match.
    pub line: u64,
    /// Zero-based byte column within the line.
    pub column: u64,
    /// UTF-8 byte length of the matched slice in the document.
    pub match_byte_length: u64,
    /// Short bounded preview snippet around the match.
    pub preview: String,
}

/// Search response for streaming find across a virtualized document.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VirtualDocumentFindResult {
    /// Matches collected up to `max_matches`.
    pub matches: Vec<VirtualDocumentFindMatch>,
    /// True when more matches exist beyond `max_matches`.
    pub truncated: bool,
}

enum BackingStore {
    Mmap(Mmap),
    Owned(Vec<u8>),
    Rope(Rope),
}

struct VirtualDocument {
    #[allow(dead_code)]
    path: PathBuf,
    store: BackingStore,
    /// Byte offset of line `i * SPARSE_LINE_STRIDE`.
    sparse_line_offsets: Vec<usize>,
    total_lines: usize,
    max_sampled_line_bytes: usize,
    is_read_only: bool,
}

impl VirtualDocument {
    fn open(path: &Path) -> Result<(Self, bool), String> {
        let metadata =
            std::fs::metadata(path).map_err(|err| format!("Unable to stat file: {err}"))?;
        if !metadata.is_file() {
            return Err("Virtualized editor only supports regular files".to_string());
        }
        let byte_len = metadata.len();
        if byte_len > MAX_VIRTUAL_FILE_BYTES {
            return Err(format!(
                "File exceeds the {} GiB virtualized viewer limit",
                MAX_VIRTUAL_FILE_BYTES / (1024 * 1024 * 1024)
            ));
        }

        let mut file = File::open(path).map_err(|err| format!("Unable to open file: {err}"))?;
        let probe_len = (byte_len as usize).min(BINARY_PROBE_BYTES);
        let mut probe = vec![0u8; probe_len];
        if probe_len > 0 {
            file.read_exact(&mut probe)
                .map_err(|err| format!("Unable to probe file header: {err}"))?;
        }
        let is_binary = memchr::memchr(0, &probe).is_some();

        let store = if byte_len == 0 {
            BackingStore::Owned(Vec::new())
        } else {
            // Safety: `metadata.is_file()` verified a regular file; callers still
            // bound slices and fall back to owned bytes if mapping fails.
            match unsafe { Mmap::map(&file) } {
                Ok(mmap) => BackingStore::Mmap(mmap),
                Err(_) => {
                    let mut owned = Vec::with_capacity(byte_len as usize);
                    let mut reopen =
                        File::open(path).map_err(|err| format!("Unable to reopen file: {err}"))?;
                    reopen
                        .read_to_end(&mut owned)
                        .map_err(|err| format!("Unable to read file: {err}"))?;
                    BackingStore::Owned(owned)
                }
            }
        };

        let bytes = match &store {
            BackingStore::Mmap(m) => m.as_ref(),
            BackingStore::Owned(v) => v.as_slice(),
            BackingStore::Rope(_) => unreachable!(),
        };

        let (sparse_line_offsets, total_lines, max_sampled_line_bytes) =
            build_sparse_line_index(bytes);

        let doc = Self {
            path: path.to_path_buf(),
            store,
            sparse_line_offsets,
            total_lines,
            max_sampled_line_bytes,
            is_read_only: true,
        };
        Ok((doc, is_binary))
    }

    fn byte_len(&self) -> usize {
        match &self.store {
            BackingStore::Mmap(m) => m.len(),
            BackingStore::Owned(v) => v.len(),
            BackingStore::Rope(r) => r.len_bytes(),
        }
    }

    fn read_lines(
        &self,
        start_line: usize,
        line_count: usize,
        max_chars_per_line: usize,
    ) -> VirtualDocumentLinesPage {
        let cap = line_count.clamp(1, 2_000);
        let char_cap = max_chars_per_line.clamp(64, 16_384);
        match &self.store {
            BackingStore::Rope(rope) => {
                let total = rope.len_lines().max(1);
                let mut lines = Vec::new();
                if start_line < total {
                    let end = (start_line + cap).min(total);
                    for idx in start_line..end {
                        let slice = rope.line(idx);
                        let raw = slice.to_string();
                        let trimmed = raw.trim_end_matches(['\r', '\n']);
                        lines.push(clip_line(idx as u64, trimmed.as_bytes(), char_cap));
                    }
                }
                VirtualDocumentLinesPage {
                    start_line: start_line as u64,
                    total_lines: total as u64,
                    lines,
                }
            }
            BackingStore::Mmap(m) => {
                self.read_lines_from_bytes(m.as_ref(), start_line, cap, char_cap)
            }
            BackingStore::Owned(v) => {
                self.read_lines_from_bytes(v.as_slice(), start_line, cap, char_cap)
            }
        }
    }

    fn read_lines_from_bytes(
        &self,
        bytes: &[u8],
        start_line: usize,
        cap: usize,
        char_cap: usize,
    ) -> VirtualDocumentLinesPage {
        let mut lines = Vec::with_capacity(cap.min(256));
        if start_line >= self.total_lines {
            return VirtualDocumentLinesPage {
                start_line: start_line as u64,
                total_lines: self.total_lines as u64,
                lines,
            };
        }

        let Some(mut offset) = self.byte_offset_of_line(bytes, start_line) else {
            return VirtualDocumentLinesPage {
                start_line: start_line as u64,
                total_lines: self.total_lines as u64,
                lines,
            };
        };

        let end_line = (start_line + cap).min(self.total_lines);
        for line_idx in start_line..end_line {
            if offset >= bytes.len() {
                lines.push(VirtualDocumentLine {
                    line_number: line_idx as u64,
                    text: String::new(),
                    full_byte_length: 0,
                    truncated: false,
                });
                continue;
            }
            let next_nl = memchr::memchr(b'\n', &bytes[offset..]).map(|rel| offset + rel);
            let line_end = next_nl.unwrap_or(bytes.len());
            let mut content_end = line_end;
            if content_end > offset && bytes[content_end - 1] == b'\r' {
                content_end -= 1;
            }
            lines.push(clip_line(
                line_idx as u64,
                &bytes[offset..content_end],
                char_cap,
            ));
            offset = match next_nl {
                Some(nl) => nl + 1,
                None => bytes.len(),
            };
        }

        VirtualDocumentLinesPage {
            start_line: start_line as u64,
            total_lines: self.total_lines as u64,
            lines,
        }
    }

    fn byte_offset_of_line(&self, bytes: &[u8], target_line: usize) -> Option<usize> {
        if target_line >= self.total_lines {
            return None;
        }
        let checkpoint_idx = target_line / SPARSE_LINE_STRIDE;
        let mut offset = *self.sparse_line_offsets.get(checkpoint_idx)?;
        let mut remaining = target_line % SPARSE_LINE_STRIDE;
        while remaining > 0 {
            let rel = memchr::memchr(b'\n', &bytes[offset..])?;
            offset += rel + 1;
            remaining -= 1;
        }
        Some(offset)
    }

    fn line_and_column_for_offset(&self, bytes: &[u8], byte_offset: usize) -> (u64, u64) {
        let checkpoint_idx = match self.sparse_line_offsets.binary_search(&byte_offset) {
            Ok(exact) => exact,
            Err(insert) => insert.saturating_sub(1),
        };
        let mut line = checkpoint_idx * SPARSE_LINE_STRIDE;
        let base = self
            .sparse_line_offsets
            .get(checkpoint_idx)
            .copied()
            .unwrap_or(0);
        let bounded = byte_offset.min(bytes.len());
        let mut line_start = base;
        if bounded > base {
            line += memchr_iter(b'\n', &bytes[base..bounded]).count();
            if let Some(last_nl) = memchr::memrchr(b'\n', &bytes[base..bounded]) {
                line_start = base + last_nl + 1;
            }
        }
        (line as u64, bounded.saturating_sub(line_start) as u64)
    }

    fn find(
        &self,
        query: &str,
        case_sensitive: bool,
        max_matches: usize,
        start_offset: usize,
    ) -> VirtualDocumentFindResult {
        if query.is_empty() {
            return VirtualDocumentFindResult {
                matches: Vec::new(),
                truncated: false,
            };
        }
        let limit = max_matches.clamp(1, 5_000);
        match &self.store {
            BackingStore::Mmap(m) => {
                self.find_in_bytes(m.as_ref(), query, case_sensitive, limit, start_offset)
            }
            BackingStore::Owned(v) => {
                self.find_in_bytes(v.as_slice(), query, case_sensitive, limit, start_offset)
            }
            BackingStore::Rope(rope) => {
                let text = rope.to_string();
                self.find_in_bytes(text.as_bytes(), query, case_sensitive, limit, start_offset)
            }
        }
    }

    fn find_in_bytes(
        &self,
        bytes: &[u8],
        query: &str,
        case_sensitive: bool,
        limit: usize,
        start_offset: usize,
    ) -> VirtualDocumentFindResult {
        let mut matches = Vec::new();
        let mut truncated = false;
        let search_start = start_offset.min(bytes.len());
        if search_start >= bytes.len() {
            return VirtualDocumentFindResult { matches, truncated };
        }

        if case_sensitive {
            let finder = memmem::Finder::new(query.as_bytes());
            for rel in finder.find_iter(&bytes[search_start..]) {
                if matches.len() >= limit {
                    truncated = true;
                    break;
                }
                let abs = search_start + rel;
                let (line, col) = self.line_and_column_for_offset(bytes, abs);
                matches.push(VirtualDocumentFindMatch {
                    byte_offset: abs as u64,
                    line,
                    column: col,
                    match_byte_length: query.len() as u64,
                    preview: extract_preview(bytes, abs, query.len()),
                });
            }
        } else if query.is_ascii() {
            let needle_lower = query.to_ascii_lowercase();
            let needle = needle_lower.as_bytes();
            let rare_idx = Self::rarest_ascii_needle_index(needle);
            let rare_lo = needle[rare_idx];
            let rare_hi = rare_lo.to_ascii_uppercase();
            let mut pos = search_start;
            while pos + needle.len() <= bytes.len() {
                let scan_start = pos + rare_idx;
                let scan_end = bytes.len() - (needle.len() - 1 - rare_idx);
                let next_rel = if rare_lo == rare_hi {
                    memchr::memchr(rare_lo, &bytes[scan_start..scan_end])
                } else {
                    memchr::memchr2(rare_lo, rare_hi, &bytes[scan_start..scan_end])
                };
                let Some(rel) = next_rel else { break };
                let candidate = pos + rel;
                if bytes[candidate..candidate + needle.len()].eq_ignore_ascii_case(needle) {
                    if matches.len() >= limit {
                        truncated = true;
                        break;
                    }
                    let (line, col) = self.line_and_column_for_offset(bytes, candidate);
                    matches.push(VirtualDocumentFindMatch {
                        byte_offset: candidate as u64,
                        line,
                        column: col,
                        match_byte_length: needle.len() as u64,
                        preview: extract_preview(bytes, candidate, needle.len()),
                    });
                    pos = candidate + needle.len().max(1);
                } else {
                    pos = candidate + 1;
                }
            }
        } else {
            // Full Unicode case-insensitive search (e.g., `é` matching `É`).
            // Scan line-by-line via SIMD memchr and skip pure-ASCII lines in O(1) word checks.
            let needle_chars: Vec<char> = query.to_lowercase().chars().collect();
            if !needle_chars.is_empty() {
                let mut pos = search_start;
                while pos < bytes.len() {
                    let next_nl = memchr::memchr(b'\n', &bytes[pos..]).map(|r| pos + r);
                    let line_end = next_nl.unwrap_or(bytes.len());
                    let line_bytes = &bytes[pos..line_end];
                    if !line_bytes.is_ascii() {
                        if let Ok(line_str) = std::str::from_utf8(line_bytes) {
                            let mut folded: Vec<(char, usize, usize)> =
                                Vec::with_capacity(line_str.len());
                            for (char_start, ch) in line_str.char_indices() {
                                let char_end = char_start + ch.len_utf8();
                                for lower in ch.to_lowercase() {
                                    folded.push((lower, char_start, char_end));
                                }
                            }
                            let mut idx = 0usize;
                            while idx + needle_chars.len() <= folded.len() {
                                let mut matched = true;
                                for (k, &expected) in needle_chars.iter().enumerate() {
                                    if folded[idx + k].0 != expected {
                                        matched = false;
                                        break;
                                    }
                                }
                                if matched {
                                    if matches.len() >= limit {
                                        truncated = true;
                                        break;
                                    }
                                    let rel_start = folded[idx].1;
                                    let rel_end = folded[idx + needle_chars.len() - 1].2;
                                    let abs = pos + rel_start;
                                    let match_len = rel_end.saturating_sub(rel_start).max(1);
                                    let (line, col) = self.line_and_column_for_offset(bytes, abs);
                                    matches.push(VirtualDocumentFindMatch {
                                        byte_offset: abs as u64,
                                        line,
                                        column: col,
                                        match_byte_length: match_len as u64,
                                        preview: extract_preview(bytes, abs, match_len),
                                    });
                                    idx += needle_chars.len();
                                } else {
                                    idx += 1;
                                }
                            }
                            if truncated {
                                break;
                            }
                        }
                    }
                    pos = match next_nl {
                        Some(nl) => nl + 1,
                        None => bytes.len(),
                    };
                }
            }
        }

        VirtualDocumentFindResult { matches, truncated }
    }

    /// Selects the least-frequent ASCII byte position in a lowercased needle so
    /// SIMD `memchr`/`memchr2` skips common characters (spaces, vowels, `t`, `n`, `s`).
    fn rarest_ascii_needle_index(needle: &[u8]) -> usize {
        fn rank(byte: u8) -> u8 {
            match byte {
                b' ' | b'\n' | b'\t' | b'e' => 10,
                b't' | b'a' | b'o' | b'i' | b'n' | b's' | b'r' => 8,
                b'h' | b'l' | b'd' | b'c' | b'u' | b'm' | b'_' | b'.' | b'/' => 6,
                b'p' | b'f' | b'g' | b'w' | b'y' | b'b' | b'v' | b'0'..=b'9' => 4,
                b'k' | b'j' | b'x' | b'q' | b'z' => 1,
                _ => 2,
            }
        }
        let mut best_idx = 0usize;
        let mut best_rank = u8::MAX;
        for (idx, &byte) in needle.iter().enumerate() {
            let r = rank(byte);
            if r < best_rank {
                best_rank = r;
                best_idx = idx;
                if r == 1 {
                    break;
                }
            }
        }
        best_idx
    }

    /// Lazily promotes the mapped/owned buffer into an editable `ropey::Rope`
    /// and applies a byte-range replacement.
    pub(crate) fn replace_byte_range(
        &mut self,
        start_byte: usize,
        end_byte: usize,
        replacement: &str,
    ) -> Result<(), String> {
        self.promote_to_rope()?;
        if let BackingStore::Rope(rope) = &mut self.store {
            let clamped_start = start_byte.min(rope.len_bytes());
            let clamped_end = end_byte.clamp(clamped_start, rope.len_bytes());
            let start_char = rope.byte_to_char(clamped_start);
            let end_char = rope.byte_to_char(clamped_end);
            rope.remove(start_char..end_char);
            rope.insert(start_char, replacement);
            self.total_lines = rope.len_lines().max(1);
            self.is_read_only = false;
        }
        Ok(())
    }

    fn promote_to_rope(&mut self) -> Result<(), String> {
        if matches!(self.store, BackingStore::Rope(_)) {
            return Ok(());
        }
        let text = match &self.store {
            BackingStore::Mmap(m) => String::from_utf8_lossy(m.as_ref()).into_owned(),
            BackingStore::Owned(v) => String::from_utf8_lossy(v.as_slice()).into_owned(),
            BackingStore::Rope(_) => unreachable!(),
        };
        self.store = BackingStore::Rope(Rope::from_str(&text));
        self.is_read_only = false;
        Ok(())
    }
}

fn build_sparse_line_index(bytes: &[u8]) -> (Vec<usize>, usize, usize) {
    let mut offsets = vec![0usize];
    let mut line_index = 0usize;
    let mut line_start = 0usize;
    let mut max_line_bytes = 0usize;

    for nl_pos in memchr_iter(b'\n', bytes) {
        let len = nl_pos.saturating_sub(line_start);
        if len > max_line_bytes {
            max_line_bytes = len;
        }
        line_index += 1;
        line_start = nl_pos + 1;
        if line_index % SPARSE_LINE_STRIDE == 0 && line_start <= bytes.len() {
            offsets.push(line_start);
        }
    }

    let trailing_len = bytes.len().saturating_sub(line_start);
    if trailing_len > max_line_bytes {
        max_line_bytes = trailing_len;
    }

    // Match editor TextLineIndex semantics: a trailing '\n' does not add an extra empty line.
    let total_lines = if bytes.is_empty() {
        1
    } else if bytes.last() == Some(&b'\n') {
        line_index.max(1)
    } else {
        line_index + 1
    };

    (offsets, total_lines, max_line_bytes)
}

fn clip_line(line_number: u64, raw_bytes: &[u8], max_chars: usize) -> VirtualDocumentLine {
    let full_byte_length = raw_bytes.len() as u64;
    // Fast-path byte cap before UTF-8 decoding so a 50 MiB single-line minified file
    // never allocates 50 MiB just to take the first 2,048 characters.
    let byte_budget = max_chars.saturating_mul(4).min(raw_bytes.len());
    let mut slice = &raw_bytes[..byte_budget];
    // Trim incomplete trailing UTF-8 continuation bytes if we cut mid-codepoint.
    if byte_budget < raw_bytes.len() {
        while !slice.is_empty() && (slice[slice.len() - 1] & 0b1100_0000) == 0b1000_0000 {
            slice = &slice[..slice.len() - 1];
        }
        if !slice.is_empty() && slice[slice.len() - 1] >= 0b1100_0000 {
            slice = &slice[..slice.len() - 1];
        }
    }
    let decoded = String::from_utf8_lossy(slice);
    let mut text = String::new();
    let mut count = 0usize;
    let mut truncated = byte_budget < raw_bytes.len();
    for ch in decoded.chars() {
        if count >= max_chars {
            truncated = true;
            break;
        }
        text.push(ch);
        count += 1;
    }
    VirtualDocumentLine {
        line_number,
        text,
        full_byte_length,
        truncated,
    }
}

fn extract_preview(bytes: &[u8], match_offset: usize, match_len: usize) -> String {
    let line_start = memchr::memrchr(b'\n', &bytes[..match_offset])
        .map(|pos| pos + 1)
        .unwrap_or(0);
    let line_end = memchr::memchr(b'\n', &bytes[match_offset..])
        .map(|rel| match_offset + rel)
        .unwrap_or(bytes.len());
    let window_start = match_offset.saturating_sub(48).max(line_start);
    let window_end = (match_offset + match_len + 96).min(line_end);
    let mut slice = &bytes[window_start..window_end];
    if let Some(&b'\r') = slice.last() {
        slice = &slice[..slice.len() - 1];
    }
    String::from_utf8_lossy(slice).trim().to_string()
}

struct Registry {
    next_handle: AtomicU64,
    docs: Mutex<HashMap<u64, Arc<Mutex<VirtualDocument>>>>,
}

fn registry() -> &'static Registry {
    static REGISTRY: OnceLock<Registry> = OnceLock::new();
    REGISTRY.get_or_init(|| Registry {
        next_handle: AtomicU64::new(1),
        docs: Mutex::new(HashMap::new()),
    })
}

/// Opens a regular file in the virtualized document registry and returns its
/// handle and indexed metadata.
pub fn open_document(path: &Path) -> Result<VirtualDocumentOpenInfo, String> {
    let (doc, is_binary) = VirtualDocument::open(path)?;
    let info = VirtualDocumentOpenInfo {
        handle: 0,
        byte_length: doc.byte_len() as u64,
        line_count: doc.total_lines as u64,
        max_sampled_line_bytes: doc.max_sampled_line_bytes as u64,
        is_read_only: doc.is_read_only,
        is_binary,
    };
    if is_binary {
        return Ok(info);
    }
    let handle = registry().next_handle.fetch_add(1, Ordering::Relaxed);
    let mut guard = registry()
        .docs
        .lock()
        .map_err(|_| "Virtual document registry lock poisoned".to_string())?;
    guard.insert(handle, Arc::new(Mutex::new(doc)));
    Ok(VirtualDocumentOpenInfo { handle, ..info })
}

/// Reads a bounded viewport window of lines from an open virtualized document.
pub fn read_lines(
    handle: u64,
    start_line: u64,
    line_count: u64,
    max_chars_per_line: u64,
) -> Result<VirtualDocumentLinesPage, String> {
    let entry = {
        let guard = registry()
            .docs
            .lock()
            .map_err(|_| "Virtual document registry lock poisoned".to_string())?;
        guard
            .get(&handle)
            .cloned()
            .ok_or_else(|| format!("Unknown virtual document handle {handle}"))?
    };
    let doc = entry
        .lock()
        .map_err(|_| "Virtual document lock poisoned".to_string())?;
    Ok(doc.read_lines(
        start_line as usize,
        line_count as usize,
        max_chars_per_line as usize,
    ))
}

/// Runs a SIMD-accelerated streaming search over an open virtualized document.
pub fn find_in_document(
    handle: u64,
    query: &str,
    case_sensitive: bool,
    max_matches: u64,
    start_offset: u64,
) -> Result<VirtualDocumentFindResult, String> {
    let entry = {
        let guard = registry()
            .docs
            .lock()
            .map_err(|_| "Virtual document registry lock poisoned".to_string())?;
        guard
            .get(&handle)
            .cloned()
            .ok_or_else(|| format!("Unknown virtual document handle {handle}"))?
    };
    let doc = entry
        .lock()
        .map_err(|_| "Virtual document lock poisoned".to_string())?;
    Ok(doc.find(
        query,
        case_sensitive,
        max_matches as usize,
        start_offset as usize,
    ))
}

/// Closes a handle and drops its underlying memory mapping or rope.
pub fn close_document(handle: u64) -> bool {
    let Ok(mut guard) = registry().docs.lock() else {
        return false;
    };
    guard.remove(&handle).is_some()
}

/// Applies a byte-range edit to an open virtualized document by lazily
/// upgrading it to a `ropey::Rope`.
pub fn edit_byte_range(
    handle: u64,
    start_byte: u64,
    end_byte: u64,
    replacement: &str,
) -> Result<u64, String> {
    let entry = {
        let guard = registry()
            .docs
            .lock()
            .map_err(|_| "Virtual document registry lock poisoned".to_string())?;
        guard
            .get(&handle)
            .cloned()
            .ok_or_else(|| format!("Unknown virtual document handle {handle}"))?
    };
    let mut doc = entry
        .lock()
        .map_err(|_| "Virtual document lock poisoned".to_string())?;
    doc.replace_byte_range(start_byte as usize, end_byte as usize, replacement)?;
    Ok(doc.total_lines as u64)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::time::{SystemTime, UNIX_EPOCH};

    struct TempFileGuard(PathBuf);
    impl TempFileGuard {
        fn new(name: &str) -> Self {
            let nanos = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0);
            let path = std::env::temp_dir().join(format!(
                "macidea-vdoc-{}-{name}-{nanos}.txt",
                std::process::id()
            ));
            Self(path)
        }
    }
    impl Drop for TempFileGuard {
        fn drop(&mut self) {
            let _ = std::fs::remove_file(&self.0);
        }
    }

    #[test]
    fn virtual_document_indexes_reads_searches_and_closes_multi_megabyte_file() {
        let guard = TempFileGuard::new("multi-mb");
        let total_lines = 40_000usize;
        {
            let mut file = File::create(&guard.0).expect("temp file");
            for i in 0..total_lines {
                if i == 25_123 {
                    writeln!(file, "line-{i:05}: TARGET_MARKER payload alpha beta").unwrap();
                } else {
                    writeln!(
                        file,
                        "line-{i:05}: 0123456789abcdef0123456789abcdef0123456789abcdef"
                    )
                    .unwrap();
                }
            }
            file.flush().unwrap();
        }

        let opened = open_document(&guard.0).expect("open virtual document");
        assert!(!opened.is_binary);
        assert!(opened.handle > 0);
        assert_eq!(opened.line_count, total_lines as u64);

        let page = read_lines(opened.handle, 25_122, 3, 256).expect("read lines");
        assert_eq!(page.lines.len(), 3);
        assert_eq!(page.lines[0].line_number, 25_122);
        assert!(page.lines[1].text.contains("TARGET_MARKER"));
        assert!(!page.lines[1].truncated);

        let search = find_in_document(opened.handle, "target_marker", false, 10, 0).expect("find");
        assert_eq!(search.matches.len(), 1);
        assert_eq!(search.matches[0].line, 25_123);
        assert_eq!(search.matches[0].column, 12);
        assert!(!search.truncated);

        assert!(close_document(opened.handle));
        assert!(!close_document(opened.handle));
    }

    #[test]
    fn virtual_document_clips_huge_single_line_and_upgrades_to_rope_on_edit() {
        let guard = TempFileGuard::new("long-line");
        {
            let mut file = File::create(&guard.0).expect("temp file");
            let long_line = "x".repeat(20_000);
            write!(file, "{long_line}\nsecond line\n").unwrap();
            file.flush().unwrap();
        }

        let (mut doc, is_binary) = VirtualDocument::open(&guard.0).expect("open");
        assert!(!is_binary);
        assert_eq!(doc.total_lines, 2);
        let page = doc.read_lines(0, 2, 128);
        assert_eq!(page.lines[0].text.len(), 128);
        assert!(page.lines[0].truncated);
        assert_eq!(page.lines[0].full_byte_length, 20_000);

        doc.replace_byte_range(0, 5, "HELLO").expect("rope edit");
        let after = doc.read_lines(0, 1, 64);
        assert!(after.lines[0].text.starts_with("HELLOxxx"));
        assert!(!doc.is_read_only);
    }

    #[test]
    fn virtual_document_unicode_case_insensitive_search_matches_accented_text() {
        let guard = TempFileGuard::new("unicode-find");
        {
            let mut file = File::create(&guard.0).expect("temp file");
            writeln!(file, "pure ascii line").unwrap();
            writeln!(file, "中文前缀 CAFÉ résumé ÉLITE").unwrap();
            file.flush().unwrap();
        }
        let opened = open_document(&guard.0).expect("open");
        let found = find_in_document(opened.handle, "café", false, 10, 0).expect("find");
        assert_eq!(found.matches.len(), 1);
        assert_eq!(found.matches[0].line, 1);
        assert_eq!(found.matches[0].column, "中文前缀 ".len() as u64);
        assert_eq!(found.matches[0].match_byte_length, "CAFÉ".len() as u64);

        let found_e = find_in_document(opened.handle, "é", false, 10, 0).expect("find é");
        assert_eq!(found_e.matches.len(), 4);
        assert!(close_document(opened.handle));
    }

    #[test]
    fn virtual_document_ascii_case_insensitive_rarest_byte_scan_matches_boundaries() {
        let guard = TempFileGuard::new("ascii-rare-find");
        {
            let mut file = File::create(&guard.0).expect("temp file");
            writeln!(file, "enter_Zebra_token and ENTER_zebra_TOKEN at end").unwrap();
            writeln!(file, "prefix enter_zEbRa_token").unwrap();
            file.flush().unwrap();
        }
        let opened = open_document(&guard.0).expect("open");
        let found = find_in_document(opened.handle, "enter_zebra_token", false, 10, 0)
            .expect("find case-insensitive");
        assert_eq!(found.matches.len(), 3);
        assert_eq!(found.matches[0].line, 0);
        assert_eq!(found.matches[0].column, 0);
        assert_eq!(found.matches[1].line, 0);
        assert_eq!(found.matches[2].line, 1);
        assert!(close_document(opened.handle));
    }
}
