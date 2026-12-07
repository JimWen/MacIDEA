//! Atomic disk-backed persistence for workspace search indexes.
//!
//! Snapshots are written outside the project workspace (under the host cache
//! directory or `MACIDEA_SEARCH_INDEX_CACHE_DIR`) so repositories never acquire
//! untracked cache files. Every restored entry is verified against live
//! `(size, mtime_secs, mtime_nanos, inode, mode, ctime_secs, ctime_nanos)`
//! metadata before reuse.

use crate::project::files::VisibilityRules;
use crate::project::search_index::{ContentIndexState, IndexedSymbol};
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use flate2::Compression;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::fs::{self, Metadata, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::UNIX_EPOCH;

const SNAPSHOT_MAGIC: [u8; 8] = *b"MACIDX02";
const SNAPSHOT_SCHEMA_VERSION: u32 = 2;
/// Upper bound on decompressed snapshot payload accepted from disk (64 MiB).
const MAX_DECOMPRESSED_SNAPSHOT_BYTES: u64 = 64 * 1024 * 1024;
/// Upper bound on compressed snapshot file read from disk (32 MiB).
const MAX_COMPRESSED_SNAPSHOT_BYTES: u64 = 32 * 1024 * 1024;

static NEXT_TEMP_SEQ: AtomicU64 = AtomicU64::new(1);

/// Lightweight filesystem stamp used to validate whether a persisted file entry
/// is still fresh without re-reading file contents. Includes permission bits and
/// status-change timestamps so `chmod` transitions invalidate cached entries.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct FileStamp {
    pub(crate) size: u64,
    pub(crate) mtime_secs: i64,
    pub(crate) mtime_nanos: u32,
    pub(crate) inode: u64,
    pub(crate) mode: u32,
    pub(crate) ctime_secs: i64,
    pub(crate) ctime_nanos: u32,
}

impl FileStamp {
    /// Extracts a deterministic metadata stamp from `symlink_metadata`.
    pub(crate) fn from_metadata(metadata: &Metadata) -> Self {
        let (mtime_secs, mtime_nanos) = metadata
            .modified()
            .ok()
            .and_then(|modified| match modified.duration_since(UNIX_EPOCH) {
                Ok(duration) => Some((duration.as_secs() as i64, duration.subsec_nanos())),
                Err(error) => {
                    let duration = error.duration();
                    Some((-(duration.as_secs() as i64), duration.subsec_nanos()))
                }
            })
            .unwrap_or((0, 0));

        #[cfg(unix)]
        let (inode, mode, ctime_secs, ctime_nanos) = {
            use std::os::unix::fs::MetadataExt;
            (
                metadata.ino(),
                metadata.mode(),
                metadata.ctime(),
                metadata.ctime_nsec().max(0) as u32,
            )
        };
        #[cfg(not(unix))]
        let (inode, mode, ctime_secs, ctime_nanos) =
            (0, u32::from(metadata.permissions().readonly()), 0, 0);

        Self {
            size: metadata.len(),
            mtime_secs,
            mtime_nanos,
            inode,
            mode,
            ctime_secs,
            ctime_nanos,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct PersistedSymbol {
    name: String,
    kind: String,
    line: usize,
    utf16_column: usize,
    signature: String,
    doc_comment: Option<String>,
}

/// Serialized representation of one indexed workspace file.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub(crate) struct PersistedFileEntry {
    pub(crate) path: String,
    pub(crate) stamp: FileStamp,
    pub(crate) trigrams: Vec<u32>,
    pub(crate) content_state: u8,
    pub(crate) has_ascii_casefold_non_ascii: bool,
    symbols: Vec<PersistedSymbol>,
}

impl PersistedFileEntry {
    /// Builds a persisted file entry from live extracted search index data.
    pub(crate) fn from_extracted(
        path: String,
        stamp: FileStamp,
        trigrams: Vec<u32>,
        content_state: ContentIndexState,
        has_ascii_casefold_non_ascii: bool,
        symbols: &[IndexedSymbol],
    ) -> Self {
        Self {
            path,
            stamp,
            trigrams,
            content_state: encode_content_state(content_state),
            has_ascii_casefold_non_ascii,
            symbols: symbols
                .iter()
                .map(|symbol| PersistedSymbol {
                    name: symbol.name.clone(),
                    kind: symbol.kind.clone(),
                    line: symbol.line,
                    utf16_column: symbol.utf16_column,
                    signature: symbol.signature.clone(),
                    doc_comment: symbol.doc_comment.clone(),
                })
                .collect(),
        }
    }

    /// Converts a persisted entry back into in-memory extracted components.
    pub(crate) fn into_extracted(
        self,
    ) -> Option<(
        String,
        Vec<u32>,
        ContentIndexState,
        Vec<IndexedSymbol>,
        bool,
    )> {
        let state = decode_content_state(self.content_state)?;
        let symbols = self
            .symbols
            .into_iter()
            .map(|symbol| IndexedSymbol {
                name: symbol.name,
                kind: symbol.kind,
                line: symbol.line,
                utf16_column: symbol.utf16_column,
                signature: symbol.signature,
                doc_comment: symbol.doc_comment,
            })
            .collect();
        Some((
            self.path,
            self.trigrams,
            state,
            symbols,
            self.has_ascii_casefold_non_ascii,
        ))
    }
}

#[derive(Debug, Serialize, Deserialize)]
struct PersistedSnapshot {
    magic: [u8; 8],
    schema_version: u32,
    rules_fingerprint: [u8; 32],
    gitignore_fingerprint: [u8; 32],
    entries: Vec<PersistedFileEntry>,
}

/// Loaded persistent snapshot entries keyed by workspace-relative path.
pub(crate) struct LoadedSnapshot {
    pub(crate) entries: FxHashMap<String, PersistedFileEntry>,
    pub(crate) entry_count: usize,
}

/// Computes the deterministic SHA-256 fingerprint for visibility rules.
pub(crate) fn fingerprint_rules(rules: &VisibilityRules) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(SNAPSHOT_MAGIC);
    hasher.update(SNAPSHOT_SCHEMA_VERSION.to_le_bytes());
    let mut dirs = rules.hidden_directories.clone();
    dirs.sort();
    hasher.update((dirs.len() as u64).to_le_bytes());
    for dir in dirs {
        hasher.update((dir.len() as u64).to_le_bytes());
        hasher.update(dir.as_bytes());
    }
    let mut patterns = rules.hidden_file_patterns.clone();
    patterns.sort();
    hasher.update((patterns.len() as u64).to_le_bytes());
    for pattern in patterns {
        hasher.update((pattern.len() as u64).to_le_bytes());
        hasher.update(pattern.as_bytes());
    }
    hasher.finalize().into()
}

/// Resolves the cache directory for persisted search index snapshots, returning
/// `None` when persistence is explicitly disabled via `MACIDEA_SEARCH_INDEX_CACHE_DIR=off`.
pub(crate) fn cache_directory() -> Option<PathBuf> {
    if let Ok(explicit) = std::env::var("MACIDEA_SEARCH_INDEX_CACHE_DIR") {
        let trimmed = explicit.trim();
        if trimmed.is_empty()
            || trimmed.eq_ignore_ascii_case("off")
            || trimmed.eq_ignore_ascii_case("none")
            || trimmed == "0"
        {
            return None;
        }
        return Some(PathBuf::from(trimmed));
    }

    #[cfg(target_os = "macos")]
    if let Ok(home) = std::env::var("HOME") {
        if !home.is_empty() {
            return Some(
                PathBuf::from(home)
                    .join("Library")
                    .join("Caches")
                    .join("MacIDEA")
                    .join("search-index-v1"),
            );
        }
    }

    if let Ok(xdg) = std::env::var("XDG_CACHE_HOME") {
        if !xdg.is_empty() {
            return Some(PathBuf::from(xdg).join("macidea").join("search-index-v1"));
        }
    }
    None
}

/// Computes the deterministic snapshot file path inside `dir` for one `(root, rules)` key.
pub(crate) fn snapshot_path_in(dir: &Path, root: &Path, rules_fingerprint: &[u8; 32]) -> PathBuf {
    let mut hasher = Sha256::new();
    hasher.update(root.to_string_lossy().as_bytes());
    hasher.update([0u8]);
    hasher.update(rules_fingerprint);
    let digest = hasher.finalize();
    let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
    dir.join(format!("{hex}.idx.gz"))
}

/// Attempts to load a valid persisted snapshot from `cache_dir` matching both rule
/// and gitignore fingerprints. Returns `None` on missing, oversized, corrupted, or
/// stale cache files so indexing always falls back cleanly to live extraction.
pub(crate) fn load_snapshot_in(
    cache_dir: &Path,
    root: &Path,
    rules_fingerprint: &[u8; 32],
    gitignore_fingerprint: &[u8; 32],
) -> Option<LoadedSnapshot> {
    let path = snapshot_path_in(cache_dir, root, rules_fingerprint);
    let meta = fs::symlink_metadata(&path).ok()?;
    if !meta.file_type().is_file() || meta.len() > MAX_COMPRESSED_SNAPSHOT_BYTES {
        return None;
    }

    let file = open_readonly_nofollow(&path)?;
    let mut decoder = GzDecoder::new(file).take(MAX_DECOMPRESSED_SNAPSHOT_BYTES + 1);
    let mut raw = Vec::new();
    decoder.read_to_end(&mut raw).ok()?;
    if (raw.len() as u64) > MAX_DECOMPRESSED_SNAPSHOT_BYTES {
        return None;
    }

    let snapshot: PersistedSnapshot = bincode::deserialize(&raw).ok()?;
    if snapshot.magic != SNAPSHOT_MAGIC
        || snapshot.schema_version != SNAPSHOT_SCHEMA_VERSION
        || snapshot.rules_fingerprint != *rules_fingerprint
        || snapshot.gitignore_fingerprint != *gitignore_fingerprint
    {
        return None;
    }

    let entry_count = snapshot.entries.len();
    let mut entries = FxHashMap::with_capacity_and_hasher(entry_count, Default::default());
    for entry in snapshot.entries {
        entries.insert(entry.path.clone(), entry);
    }
    Some(LoadedSnapshot {
        entries,
        entry_count,
    })
}

/// Persists a completed workspace index snapshot atomically inside `cache_dir` with `0o600` permissions.
/// Errors are deliberately ignored because the disk cache is a pure acceleration layer.
pub(crate) fn save_snapshot_in(
    cache_dir: &Path,
    root: &Path,
    rules_fingerprint: [u8; 32],
    gitignore_fingerprint: [u8; 32],
    entries: Vec<PersistedFileEntry>,
) {
    let path = snapshot_path_in(cache_dir, root, &rules_fingerprint);
    let Some(parent) = path.parent() else {
        return;
    };
    if ensure_private_directory(parent).is_err() {
        return;
    }
    // Reject writing if destination is a symlink.
    if let Ok(meta) = fs::symlink_metadata(&path) {
        if meta.file_type().is_symlink() || meta.is_dir() {
            return;
        }
    }

    let snapshot = PersistedSnapshot {
        magic: SNAPSHOT_MAGIC,
        schema_version: SNAPSHOT_SCHEMA_VERSION,
        rules_fingerprint,
        gitignore_fingerprint,
        entries,
    };
    let Ok(encoded) = bincode::serialize(&snapshot) else {
        return;
    };
    if (encoded.len() as u64) > MAX_DECOMPRESSED_SNAPSHOT_BYTES {
        return;
    }

    let seq = NEXT_TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let temp_path = parent.join(format!(".macidea-idx-{}-{seq}.tmp", std::process::id()));

    struct TempGuard(Option<PathBuf>);
    impl Drop for TempGuard {
        fn drop(&mut self) {
            if let Some(path) = self.0.take() {
                let _ = fs::remove_file(path);
            }
        }
    }
    let mut guard = TempGuard(Some(temp_path.clone()));

    let Some(file) = create_private_temp_file(&temp_path) else {
        return;
    };
    let mut encoder = GzEncoder::new(file, Compression::fast());
    if encoder.write_all(&encoded).is_err() {
        return;
    }
    let Ok(mut file) = encoder.finish() else {
        return;
    };
    if file.flush().is_err() {
        return;
    }
    drop(file);

    if fs::rename(&temp_path, &path).is_ok() {
        guard.0 = None;
    }
}

fn ensure_private_directory(dir: &Path) -> std::io::Result<()> {
    fs::create_dir_all(dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let meta = fs::symlink_metadata(dir)?;
        if meta.file_type().is_symlink() || !meta.is_dir() {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "Cache directory cannot be a symlink",
            ));
        }
        let _ = fs::set_permissions(dir, fs::Permissions::from_mode(0o700));
    }
    Ok(())
}

fn open_readonly_nofollow(path: &Path) -> Option<fs::File> {
    let mut opts = OpenOptions::new();
    opts.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.custom_flags(libc::O_NOFOLLOW);
    }
    opts.open(path).ok()
}

fn create_private_temp_file(path: &Path) -> Option<fs::File> {
    let mut opts = OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600).custom_flags(libc::O_NOFOLLOW);
    }
    opts.open(path).ok()
}

fn encode_content_state(state: ContentIndexState) -> u8 {
    match state {
        ContentIndexState::Indexed => 0,
        ContentIndexState::ShortText => 1,
        ContentIndexState::Binary => 2,
        ContentIndexState::UnreadableOrOversize => 3,
    }
}

fn decode_content_state(code: u8) -> Option<ContentIndexState> {
    match code {
        0 => Some(ContentIndexState::Indexed),
        1 => Some(ContentIndexState::ShortText),
        2 => Some(ContentIndexState::Binary),
        3 => Some(ContentIndexState::UnreadableOrOversize),
        _ => None,
    }
}
