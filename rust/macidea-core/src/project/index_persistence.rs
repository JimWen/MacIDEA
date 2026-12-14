//! Atomic disk-backed persistence for workspace search indexes.
//!
//! Snapshots are written outside the project workspace (under the host cache
//! directory or `MACIDEA_SEARCH_INDEX_CACHE_DIR`) so repositories never acquire
//! untracked cache files. Every restored entry is verified against live
//! `(size, mtime_secs, mtime_nanos, inode, mode, ctime_secs, ctime_nanos)`
//! metadata before reuse.

use crate::project::files::VisibilityRules;
use crate::project::search_index::{ContentIndexState, IndexedSymbol, IndexedSymbolKind};
use bincode::Options;
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use flate2::Compression;
use roaring::RoaringBitmap;
use rustc_hash::FxHashMap;
use serde::ser::SerializeSeq;
use serde::{Deserialize, Serialize, Serializer};
use sha2::{Digest, Sha256};
use std::fs::{self, Metadata, OpenOptions};
use std::io::{self, BufRead, BufReader, BufWriter, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const SNAPSHOT_MAGIC: [u8; 8] = *b"MACIDX03";
const SNAPSHOT_SCHEMA_VERSION: u32 = 3;
// Invalidate snapshots built without C-family symbols even when file stamps match.
const SYMBOL_EXTRACTOR_VERSION: u32 = 1;
const MAX_PERSISTED_TRIGRAMS: u64 = 1_000_000;
const MAX_BITMAP_BYTES_PER_TRIGRAM: u64 = 4 * 1024 * 1024;
/// Upper bound on decompressed snapshot payload accepted from disk (64 MiB).
const MAX_DECOMPRESSED_SNAPSHOT_BYTES: u64 = 64 * 1024 * 1024;
/// Upper bound on compressed snapshot file read from disk (32 MiB).
const MAX_COMPRESSED_SNAPSHOT_BYTES: u64 = 32 * 1024 * 1024;
/// Upper bound on indexed file entries accepted from one persisted snapshot.
const MAX_SNAPSHOT_ENTRIES: u64 = 500_000;
/// Cap initial HashMap preallocation so truncated or malicious headers cannot OOM.
const MAX_INITIAL_ENTRY_PREALLOC: usize = 16_384;
/// Maximum persisted workspace snapshot files retained in one cache directory.
const MAX_CACHED_SNAPSHOT_FILES: usize = 64;
/// Age threshold after which orphaned temporary snapshot files are pruned.
const STALE_TEMP_FILE_AGE: Duration = Duration::from_secs(60);
/// Buffer size used for streaming gzip/bincode reads and writes.
const STREAM_BUFFER_BYTES: usize = 64 * 1024;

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
    kind: IndexedSymbolKind,
    line: usize,
    utf16_column: usize,
    signature: String,
}

#[derive(Serialize)]
struct PersistedSymbolRef<'a> {
    name: &'a str,
    kind: IndexedSymbolKind,
    line: usize,
    utf16_column: usize,
    signature: &'a str,
}

struct SymbolSliceRef<'a>(&'a [IndexedSymbol]);

impl Serialize for SymbolSliceRef<'_> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut seq = serializer.serialize_seq(Some(self.0.len()))?;
        for symbol in self.0 {
            seq.serialize_element(&PersistedSymbolRef {
                name: &symbol.name,
                kind: symbol.kind,
                line: symbol.line,
                utf16_column: symbol.utf16_column,
                signature: &symbol.signature,
            })?;
        }
        seq.end()
    }
}

/// Borrowed wire-compatible view of one indexed workspace file for zero-copy streaming saves.
#[derive(Serialize)]
pub(crate) struct PersistedFileEntryRef<'a> {
    path: &'a str,
    stamp: FileStamp,
    content_state: u8,
    has_ascii_casefold_non_ascii: bool,
    symbols: SymbolSliceRef<'a>,
}

impl<'a> PersistedFileEntryRef<'a> {
    /// Creates a borrowed persisted view directly from in-memory index storage.
    pub(crate) fn new(
        path: &'a str,
        stamp: FileStamp,
        content_state: ContentIndexState,
        has_ascii_casefold_non_ascii: bool,
        symbols: &'a [IndexedSymbol],
    ) -> Self {
        Self {
            path,
            stamp,
            content_state: encode_content_state(content_state),
            has_ascii_casefold_non_ascii,
            symbols: SymbolSliceRef(symbols),
        }
    }
}

/// Serialized representation of one indexed workspace file.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub(crate) struct PersistedFileEntryV3 {
    pub(crate) path: String,
    pub(crate) stamp: FileStamp,
    pub(crate) content_state: u8,
    pub(crate) has_ascii_casefold_non_ascii: bool,
    symbols: Vec<PersistedSymbol>,
}

impl PersistedFileEntryV3 {
    /// Converts a persisted entry back into in-memory extracted components.
    pub(crate) fn into_extracted(
        self,
    ) -> Option<(String, ContentIndexState, Vec<IndexedSymbol>, bool)> {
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
            })
            .collect();
        Some((self.path, state, symbols, self.has_ascii_casefold_non_ascii))
    }
}

#[derive(Debug, Serialize, Deserialize)]
struct PersistedSnapshotHeader {
    magic: [u8; 8],
    schema_version: u32,
    rules_fingerprint: [u8; 32],
    gitignore_fingerprint: [u8; 32],
}

fn snapshot_bincode_options() -> impl Options + Copy {
    bincode::DefaultOptions::new()
        .with_fixint_encoding()
        .allow_trailing_bytes()
        .with_limit(MAX_DECOMPRESSED_SNAPSHOT_BYTES)
}

/// Loaded persistent snapshot entries keyed by workspace-relative path.
pub(crate) struct LoadedSnapshot {
    pub(crate) entries: FxHashMap<String, (u32, PersistedFileEntryV3)>,
    pub(crate) postings: FxHashMap<u32, RoaringBitmap>,
    pub(crate) entry_count: usize,
}

/// Fingerprints visibility and extraction rules independently of the binary layout.
pub(crate) fn fingerprint_rules(rules: &VisibilityRules) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(SNAPSHOT_MAGIC);
    hasher.update(SNAPSHOT_SCHEMA_VERSION.to_le_bytes());
    hasher.update(SYMBOL_EXTRACTOR_VERSION.to_le_bytes());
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

    // Prevent Rust unit tests using default temp workspaces from polluting the
    // user's persistent cache directory unless explicitly configured.
    #[cfg(test)]
    {
        None
    }

    #[cfg(not(test))]
    {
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
/// and gitignore fingerprints using streaming decompression. Returns `None` on
/// missing, oversized, corrupted, or stale cache files so indexing always falls
/// back cleanly to live extraction.
pub(crate) fn load_snapshot_in(
    cache_dir: &Path,
    root: &Path,
    rules_fingerprint: &[u8; 32],
    gitignore_fingerprint: &[u8; 32],
    fresh: impl Fn(&str, FileStamp) -> bool,
) -> Option<LoadedSnapshot> {
    let path = snapshot_path_in(cache_dir, root, rules_fingerprint);
    let meta = fs::symlink_metadata(&path).ok()?;
    if !meta.file_type().is_file() || meta.len() > MAX_COMPRESSED_SNAPSHOT_BYTES {
        return None;
    }

    let file = open_readonly_nofollow(&path)?;
    let bounded = GzDecoder::new(file.take(MAX_COMPRESSED_SNAPSHOT_BYTES))
        .take(MAX_DECOMPRESSED_SNAPSHOT_BYTES + 1);
    let mut reader = BufReader::with_capacity(STREAM_BUFFER_BYTES, bounded);
    let options = snapshot_bincode_options();

    let header: PersistedSnapshotHeader = options.deserialize_from(&mut reader).ok()?;
    if header.magic != SNAPSHOT_MAGIC
        || header.schema_version != SNAPSHOT_SCHEMA_VERSION
        || header.rules_fingerprint != *rules_fingerprint
        || header.gitignore_fingerprint != *gitignore_fingerprint
    {
        return None;
    }

    let declared_count: u64 = options.deserialize_from(&mut reader).ok()?;
    if declared_count > MAX_SNAPSHOT_ENTRIES {
        return None;
    }
    let entry_count = usize::try_from(declared_count).ok()?;
    let mut entries = FxHashMap::with_capacity_and_hasher(
        entry_count.min(MAX_INITIAL_ENTRY_PREALLOC),
        Default::default(),
    );
    let mut preserved_mask = RoaringBitmap::new();
    for id in 0..entry_count as u32 {
        let entry: PersistedFileEntryV3 = options.deserialize_from(&mut reader).ok()?;
        decode_content_state(entry.content_state)?;
        if fresh(&entry.path, entry.stamp) {
            preserved_mask.insert(id);
            if entries.insert(entry.path.clone(), (id, entry)).is_some() {
                return None;
            }
        }
    }
    let postings = read_postings(&mut reader, &preserved_mask, declared_count)?;

    // Drain to EOF so GzDecoder verifies the gzip CRC32 trailer and rejects
    // truncated or trailing-garbage streams, and enforce the byte ceiling.
    if !reader.fill_buf().ok()?.is_empty() || reader.get_ref().limit() == 0 {
        return None;
    }

    Some(LoadedSnapshot {
        entries,
        postings,
        entry_count,
    })
}

fn read_postings(
    reader: &mut impl Read,
    preserved_mask: &RoaringBitmap,
    file_count: u64,
) -> Option<FxHashMap<u32, RoaringBitmap>> {
    let options = snapshot_bincode_options();
    let count: u64 = options.deserialize_from(&mut *reader).ok()?;
    if count > MAX_PERSISTED_TRIGRAMS {
        return None;
    }
    let mut postings = FxHashMap::default();
    for _ in 0..count {
        let key: u32 = options.deserialize_from(&mut *reader).ok()?;
        let length: u64 = options.deserialize_from(&mut *reader).ok()?;
        if length > MAX_BITMAP_BYTES_PER_TRIGRAM || key > 0xffffff {
            return None;
        }
        // Read directly through the frame limit, before any payload-sized allocation.
        let mut frame = reader.take(length);
        let mut bitmap = RoaringBitmap::deserialize_from(&mut frame).ok()?;
        if frame.limit() != 0 || bitmap.max().is_some_and(|id| u64::from(id) >= file_count) {
            return None;
        }
        bitmap &= preserved_mask;
        if !bitmap.is_empty() && postings.insert(key, bitmap).is_some() {
            return None;
        }
    }
    Some(postings)
}

struct BoundedWriter<W> {
    inner: W,
    written: u64,
    limit: u64,
}

impl<W: Write> Write for BoundedWriter<W> {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        let allowed = self.limit.saturating_sub(self.written);
        if (buf.len() as u64) > allowed {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "Snapshot exceeds maximum uncompressed payload limit",
            ));
        }
        let written = self.inner.write(buf)?;
        self.written += written as u64;
        Ok(written)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.inner.flush()
    }
}

/// Streams a completed workspace index snapshot directly to disk inside `cache_dir`
/// with `0o600` atomic rename semantics and zero intermediate full-snapshot clones.
/// Errors are deliberately ignored because the disk cache is a pure acceleration layer.
pub(crate) fn save_snapshot_streaming_in<'a, I>(
    cache_dir: &Path,
    root: &Path,
    rules_fingerprint: [u8; 32],
    gitignore_fingerprint: [u8; 32],
    entry_count: usize,
    entries: I,
    postings: &FxHashMap<u32, RoaringBitmap>,
    cancelled: &AtomicBool,
) where
    I: IntoIterator<Item = PersistedFileEntryRef<'a>>,
{
    let Ok(declared_count) = u64::try_from(entry_count) else {
        return;
    };
    if declared_count > MAX_SNAPSHOT_ENTRIES {
        return;
    }
    let path = snapshot_path_in(cache_dir, root, &rules_fingerprint);
    let Some(parent) = path.parent() else {
        return;
    };
    if ensure_private_directory(parent).is_err() {
        return;
    }
    // Reject writing if destination is a symlink or directory.
    if let Ok(meta) = fs::symlink_metadata(&path) {
        if meta.file_type().is_symlink() || meta.is_dir() {
            return;
        }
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
    let encoder = GzEncoder::new(
        BoundedWriter {
            inner: file,
            written: 0,
            limit: MAX_COMPRESSED_SNAPSHOT_BYTES,
        },
        Compression::fast(),
    );
    let bounded = BoundedWriter {
        inner: encoder,
        written: 0,
        limit: MAX_DECOMPRESSED_SNAPSHOT_BYTES,
    };
    let mut writer = BufWriter::with_capacity(STREAM_BUFFER_BYTES, bounded);
    let options = snapshot_bincode_options();

    let header = PersistedSnapshotHeader {
        magic: SNAPSHOT_MAGIC,
        schema_version: SNAPSHOT_SCHEMA_VERSION,
        rules_fingerprint,
        gitignore_fingerprint,
    };
    if options.serialize_into(&mut writer, &header).is_err() {
        return;
    }
    if options
        .serialize_into(&mut writer, &declared_count)
        .is_err()
    {
        return;
    }

    let mut written_entries = 0usize;
    for entry in entries {
        if cancelled.load(Ordering::Relaxed) || options.serialize_into(&mut writer, &entry).is_err()
        {
            return;
        }
        written_entries += 1;
    }
    if written_entries != entry_count {
        return;
    }

    let count = postings.len() as u64;
    if count > MAX_PERSISTED_TRIGRAMS || options.serialize_into(&mut writer, &count).is_err() {
        return;
    }
    let mut keys: Vec<_> = postings.keys().copied().collect();
    keys.sort_unstable();
    for key in keys {
        let bitmap = &postings[&key];
        let length = bitmap.serialized_size() as u64;
        if cancelled.load(Ordering::Relaxed)
            || length > MAX_BITMAP_BYTES_PER_TRIGRAM
            || options.serialize_into(&mut writer, &(key, length)).is_err()
            || bitmap.serialize_into(&mut writer).is_err()
        {
            return;
        }
    }

    let Ok(bounded) = writer.into_inner() else {
        return;
    };
    let Ok(mut file) = bounded.inner.finish() else {
        return;
    };
    if file.flush().is_err() {
        return;
    }
    drop(file);

    if !cancelled.load(Ordering::Relaxed) && fs::rename(&temp_path, &path).is_ok() {
        guard.0 = None;
        prune_cache_directory(parent, &path);
    }
}

/// Opportunistically bounds disk cache growth and sweeps stale orphaned temp files.
fn prune_cache_directory(dir: &Path, keep_path: &Path) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    let now = SystemTime::now();
    let mut snapshots: Vec<(SystemTime, PathBuf)> = Vec::new();

    for entry in entries.flatten() {
        let path = entry.path();
        let Some(name) = path.file_name().and_then(|v| v.to_str()) else {
            continue;
        };
        let Ok(meta) = fs::symlink_metadata(&path) else {
            continue;
        };
        if !meta.file_type().is_file() {
            continue;
        }
        let modified = meta.modified().unwrap_or(UNIX_EPOCH);
        if name.starts_with(".macidea-idx-") && name.ends_with(".tmp") {
            if now
                .duration_since(modified)
                .is_ok_and(|age| age >= STALE_TEMP_FILE_AGE)
            {
                let _ = fs::remove_file(&path);
            }
        } else if name.ends_with(".idx.gz") && path != keep_path {
            snapshots.push((modified, path));
        }
    }

    let max_others = MAX_CACHED_SNAPSHOT_FILES.saturating_sub(1);
    if snapshots.len() > max_others {
        snapshots.sort_by_key(|(modified, _)| *modified);
        let remove_count = snapshots.len() - max_others;
        for (_, stale_path) in snapshots.into_iter().take(remove_count) {
            let _ = fs::remove_file(stale_path);
        }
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

#[cfg(test)]
mod tests {
    use super::*;

    struct TempDirGuard(PathBuf);

    impl TempDirGuard {
        fn new(label: &str) -> Self {
            let seq = NEXT_TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
            let dir = std::env::temp_dir().join(format!(
                "macidea-idx-persist-test-{}-{}-{seq}",
                label,
                std::process::id()
            ));
            fs::create_dir_all(&dir).expect("create temp test dir");
            Self(dir)
        }
    }

    impl Drop for TempDirGuard {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn sample_stamp() -> FileStamp {
        FileStamp {
            size: 128,
            mtime_secs: 1_700_000_000,
            mtime_nanos: 42,
            inode: 9001,
            mode: 0o100644,
            ctime_secs: 1_700_000_001,
            ctime_nanos: 99,
        }
    }

    #[test]
    fn section_b_rejects_excessive_counts_and_lengths_before_reading_payload() {
        for (count, length) in [
            (MAX_PERSISTED_TRIGRAMS + 1, 0),
            (1, MAX_BITMAP_BYTES_PER_TRIGRAM + 1),
        ] {
            let data = snapshot_bincode_options()
                .serialize(&(count, 1u32, length))
                .unwrap();
            let mut input = data.as_slice();
            assert!(read_postings(&mut input, &RoaringBitmap::new(), 0).is_none());
            assert_eq!(input.len(), if count == 1 { 0 } else { 12 });
        }
    }

    #[test]
    fn streaming_snapshot_roundtrip_and_corruption_guards() {
        let dir = TempDirGuard::new("roundtrip");
        let root = PathBuf::from("/workspace/sample-project");
        let rules_fp = [0x11u8; 32];
        let gitignore_fp = [0x22u8; 32];
        let symbols = vec![
            IndexedSymbol {
                name: "AlphaService".to_string(),
                kind: IndexedSymbolKind::Type,
                line: 12,
                utf16_column: 5,
                signature: "pub struct AlphaService".to_string(),
            },
            IndexedSymbol {
                name: "run".to_string(),
                kind: IndexedSymbolKind::Symbol,
                line: 20,
                utf16_column: 4,
                signature: "pub fn run(&self)".to_string(),
            },
        ];
        let postings = [0x616263, 0x646566, 0x78797a]
            .into_iter()
            .map(|key| (key, RoaringBitmap::from_iter([0])))
            .collect();

        save_snapshot_streaming_in(
            &dir.0,
            &root,
            rules_fp,
            gitignore_fp,
            1,
            std::iter::once(PersistedFileEntryRef::new(
                "src/alpha.rs",
                sample_stamp(),
                ContentIndexState::Indexed,
                true,
                &symbols,
            )),
            &postings,
            &AtomicBool::new(false),
        );

        let loaded = load_snapshot_in(&dir.0, &root, &rules_fp, &gitignore_fp, |_, _| true)
            .expect("load roundtrip");
        assert_eq!(loaded.entry_count, 1);
        let (_, entry) = loaded.entries.get("src/alpha.rs").expect("alpha entry");
        assert_eq!(entry.stamp, sample_stamp());
        let (path, state, loaded_symbols, casefold) = entry
            .clone()
            .into_extracted()
            .expect("decode persisted entry");
        assert_eq!(path, "src/alpha.rs");
        assert_eq!(loaded.postings, postings);
        assert_eq!(state, ContentIndexState::Indexed);
        assert!(casefold);
        assert_eq!(loaded_symbols.len(), 2);
        assert_eq!(loaded_symbols[0].kind.as_wire_str(), "type");
        assert_eq!(loaded_symbols[1].kind.as_wire_str(), "symbol");

        // Truncating the gzip trailer must be rejected cleanly.
        let snapshot_path = snapshot_path_in(&dir.0, &root, &rules_fp);
        let raw_bytes = fs::read(&snapshot_path).expect("read snapshot bytes");
        assert!(raw_bytes.len() > 8);
        fs::write(&snapshot_path, &raw_bytes[..raw_bytes.len() - 4]).expect("truncate gzip");
        assert!(load_snapshot_in(&dir.0, &root, &rules_fp, &gitignore_fp, |_, _| true).is_none());

        // A crafted header with declared_count exceeding MAX_SNAPSHOT_ENTRIES must be rejected.
        let options = snapshot_bincode_options();
        let file = fs::File::create(&snapshot_path).expect("rewrite crafted snapshot");
        let mut encoder = GzEncoder::new(file, Compression::fast());
        let header = PersistedSnapshotHeader {
            magic: SNAPSHOT_MAGIC,
            schema_version: SNAPSHOT_SCHEMA_VERSION,
            rules_fingerprint: rules_fp,
            gitignore_fingerprint: gitignore_fp,
        };
        options
            .serialize_into(&mut encoder, &header)
            .expect("write header");
        options
            .serialize_into(&mut encoder, &(MAX_SNAPSHOT_ENTRIES + 1))
            .expect("write oversized count");
        encoder.finish().expect("finish crafted gzip");
        assert!(load_snapshot_in(&dir.0, &root, &rules_fp, &gitignore_fp, |_, _| true).is_none());

        // Unexpected trailing bytes after a valid 0-entry payload must be rejected.
        let file = fs::File::create(&snapshot_path).expect("rewrite trailing-bytes snapshot");
        let mut encoder = GzEncoder::new(file, Compression::fast());
        options
            .serialize_into(&mut encoder, &header)
            .expect("write header");
        options
            .serialize_into(&mut encoder, &0u64)
            .expect("write zero count");
        encoder
            .write_all(b"trailing-garbage")
            .expect("write trailing bytes");
        encoder.finish().expect("finish trailing gzip");
        assert!(load_snapshot_in(&dir.0, &root, &rules_fp, &gitignore_fp, |_, _| true).is_none());
    }

    #[test]
    fn prune_cache_directory_caps_snapshot_files() {
        let dir = TempDirGuard::new("prune");
        let total = MAX_CACHED_SNAPSHOT_FILES + 5;
        for idx in 0..total {
            fs::write(dir.0.join(format!("snap-{idx:03}.idx.gz")), b"dummy")
                .expect("write dummy snapshot");
        }
        let newest = dir.0.join("newest-keep.idx.gz");
        fs::write(&newest, b"keep").expect("write newest snapshot");

        prune_cache_directory(&dir.0, &newest);

        let remaining: Vec<PathBuf> = fs::read_dir(&dir.0)
            .expect("read cache dir")
            .flatten()
            .map(|entry| entry.path())
            .filter(|path| path.extension().and_then(|ext| ext.to_str()) == Some("gz"))
            .collect();
        assert_eq!(remaining.len(), MAX_CACHED_SNAPSHOT_FILES);
        assert!(newest.exists());
    }
}
