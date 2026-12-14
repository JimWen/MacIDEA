//! Workspace traversal, file operations, search, and replacement previews.

use super::search_index::{self, UpdateOutcome, WorkspaceSearchIndex};
use crate::protocol::{invalid_relative_path, CoreError, ErrorCode};
use crate::protocol::{
    FileReadResponse, FileWriteResponse, ReplacementPreviewResponse, SearchMatch, SearchResponse,
    WorkspaceNode, WorkspaceSnapshotResponse,
};
use nucleo_matcher::pattern::{CaseMatching, Normalization, Pattern as FuzzyPattern};
use nucleo_matcher::{Config as FuzzyConfig, Matcher as FuzzyMatcher, Utf32Str};
use regex::{Regex, RegexBuilder};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs::{self, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

/// Default workspace exclusions, also used by Git discovery for generated directories.
pub(crate) const BUILT_IN_HIDDEN_DIRECTORIES: &[&str] = &[
    ".git",
    ".worktree",
    ".worktrees",
    ".build",
    ".swiftpm",
    "node_modules",
    "target",
    "build",
    "DerivedData",
    ".gradle",
    ".next",
    "dist",
    "coverage",
    "design-qa-artifacts",
];
const BUILT_IN_HIDDEN_FILE_PATTERNS: &[&str] = &[".DS_Store"];
const MAX_FILE_SIZE: u64 = 2 * 1024 * 1024;
const MAX_OPEN_FILE_SIZE: u64 = 32 * 1024 * 1024;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
/// Workspace root and visibility overrides used to build a file-tree snapshot.
pub struct WorkspaceSnapshotRequest {
    pub root: String,
    #[serde(default)]
    pub hidden_directory_names: Vec<String>,
    #[serde(default)]
    pub hidden_file_patterns: Vec<String>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
/// Bounded file, content, and symbol search options.
pub struct SearchRequest {
    pub root: String,
    pub query: String,
    #[serde(default)]
    pub case_sensitive: bool,
    #[serde(default)]
    pub whole_words: bool,
    #[serde(default)]
    pub regular_expression: bool,
    #[serde(default = "default_max_results")]
    pub max_results: usize,
    #[serde(default)]
    pub max_file_results: Option<usize>,
    #[serde(default)]
    pub max_content_results: Option<usize>,
    #[serde(default)]
    pub max_symbol_results: Option<usize>,
    #[serde(default)]
    pub hidden_directory_names: Vec<String>,
    #[serde(default)]
    pub hidden_file_patterns: Vec<String>,
    /// Comma-separated file masks such as `*.java, *.kt`; empty means no filter.
    #[serde(default)]
    pub file_mask: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
/// Workspace root and visibility rules used to warm or invalidate an index.
pub struct SearchIndexRequest {
    pub root: String,
    #[serde(default)]
    pub hidden_directory_names: Vec<String>,
    #[serde(default)]
    pub hidden_file_patterns: Vec<String>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
/// Changed workspace-relative paths to apply to a cached search index.
pub struct SearchIndexUpdateRequest {
    pub root: String,
    #[serde(default)]
    pub paths: Vec<String>,
    #[serde(default)]
    pub hidden_directory_names: Vec<String>,
    #[serde(default)]
    pub hidden_file_patterns: Vec<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
/// Search-index size and whether an incremental request required a rebuild.
pub struct SearchIndexStatusResponse {
    pub file_count: usize,
    pub symbol_count: usize,
    pub posting_count: usize,
    pub rebuilt: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
/// Search and replacement options used to produce a non-mutating preview.
pub struct ReplacementPreviewRequest {
    pub root: String,
    pub query: String,
    pub replacement: String,
    #[serde(default)]
    pub case_sensitive: bool,
    #[serde(default)]
    pub whole_words: bool,
    #[serde(default)]
    pub regular_expression: bool,
    /// Preserve all-uppercase or initial-uppercase shape from literal matches.
    #[serde(default)]
    pub preserve_case: bool,
    #[serde(default)]
    pub file_mask: String,
    #[serde(default)]
    pub paths: Vec<String>,
    /// Explicit scope opts into bounded, source-preserving preview semantics.
    /// Omission retains the legacy interpretation of an empty `paths` list.
    #[serde(default)]
    pub scope: Option<super::scoped_replacement::ReplacementScope>,
    /// Search previews may inspect read-only/hardlinked files but never write them.
    #[serde(default)]
    pub purpose: Option<super::scoped_replacement::PreviewPurpose>,
    #[serde(default)]
    pub text_overrides: HashMap<String, String>,
    #[serde(default)]
    pub hidden_directory_names: Vec<String>,
    #[serde(default)]
    pub hidden_file_patterns: Vec<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
/// Request to read one validated workspace-relative UTF-8 file.
pub struct FileReadRequest {
    pub root: String,
    pub path: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
/// Request to replace one validated workspace-relative UTF-8 file.
pub struct FileWriteRequest {
    pub root: String,
    pub path: String,
    pub text: String,
}

fn default_max_results() -> usize {
    200
}

/// Scans visible workspace entries and invalidates any stale search index.
pub fn snapshot(request: WorkspaceSnapshotRequest) -> Result<WorkspaceSnapshotResponse, CoreError> {
    let root = existing_root(&request.root)?;
    let rules = VisibilityRules::new(request.hidden_directory_names, request.hidden_file_patterns);
    let mut files = Vec::new();
    let mut stamps =
        search_index::get_cached(&root).map(|_| search_index::SnapshotStamps::default());
    let node = scan_node(&root, &root, &rules, &mut files, &mut stamps)?;
    search_index::validate_snapshot(&root, &rules, &files, stamps.as_ref());
    let has_java_source_files = files.iter().any(|path| {
        Path::new(path)
            .extension()
            .is_some_and(|ext| ext.eq_ignore_ascii_case("java"))
    });
    Ok(WorkspaceSnapshotResponse {
        root: node,
        files,
        has_java_source_files,
    })
}

/// Searches visible file paths and current file contents using the shared index.
pub fn search(request: SearchRequest) -> Result<SearchResponse, CoreError> {
    let root = existing_root(&request.root)?;
    let query = request.query.trim().to_string();
    if query.is_empty() {
        return Ok(SearchResponse {
            matches: Vec::new(),
        });
    }

    let rules = VisibilityRules::new(
        request.hidden_directory_names.clone(),
        request.hidden_file_patterns.clone(),
    );
    let index = search_index::get_or_build(&root, &rules)?;
    let index = index
        .read()
        .map_err(|_| CoreError::new(ErrorCode::Unknown, "Search index lock was poisoned"))?;
    search_with_index(&root, &request, &query, &index)
}

fn search_with_index(
    root: &Path,
    request: &SearchRequest,
    query: &str,
    index: &WorkspaceSearchIndex,
) -> Result<SearchResponse, CoreError> {
    let matcher = Matcher::new(
        query,
        request.case_sensitive,
        request.whole_words,
        request.regular_expression,
    )?;
    let masks = parse_file_mask(&request.file_mask);
    let limit = request.max_results.max(1).min(10_000);
    let file_limit = request.max_file_results.unwrap_or(limit).min(limit);
    let content_limit = request.max_content_results.unwrap_or(limit).min(limit);
    let mut matches = Vec::new();

    if file_limit > 0 {
        let allow_fuzzy = !request.regular_expression && !request.whole_words;
        let case_matching = if request.case_sensitive {
            CaseMatching::Respect
        } else {
            CaseMatching::Smart
        };
        let fuzzy_pattern =
            allow_fuzzy.then(|| FuzzyPattern::parse(query, case_matching, Normalization::Smart));
        let mut fuzzy_matcher = FuzzyMatcher::new(FuzzyConfig::DEFAULT.match_paths());
        let mut haystack_buf = Vec::new();
        let mut ranked_files: Vec<(i32, String)> = Vec::new();
        for id in index.all_file_ids() {
            crate::protocol::cancellation::check()?;
            let Some(indexed_file) = index.file(id) else {
                continue;
            };
            let path = &indexed_file.path;
            if !file_mask_allows(&masks, path) {
                continue;
            }
            if matcher.matches(path) {
                ranked_files.push((100_000 + file_match_score(path, query), path.clone()));
            } else if let Some(ref pattern) = fuzzy_pattern {
                if let Some(score) =
                    pattern.score(Utf32Str::new(path, &mut haystack_buf), &mut fuzzy_matcher)
                {
                    let depth_penalty = path.bytes().filter(|byte| *byte == b'/').count() as i32;
                    ranked_files.push(((score as i32) - depth_penalty * 2, path.clone()));
                }
            }
        }
        // Rank matching files before applying `file_limit` so exact filename matches
        // late in directory traversal order are not dropped prematurely.
        ranked_files.sort_by(|left, right| {
            right
                .0
                .cmp(&left.0)
                .then_with(|| left.1.len().cmp(&right.1.len()))
                .then_with(|| left.1.cmp(&right.1))
        });
        for (_, path) in ranked_files.into_iter().take(file_limit.min(limit)) {
            matches.push(SearchMatch {
                kind: "file".to_string(),
                path: path.clone(),
                line: None,
                preview: path,
                symbol_name: None,
            });
        }
    }

    let mut content_matches = 0;
    if content_limit > 0 && matches.len() < limit {
        for id in index.candidate_ids(query, request.regular_expression, request.case_sensitive) {
            crate::protocol::cancellation::check()?;
            if matches.len() >= limit || content_matches >= content_limit {
                break;
            }
            let Some(indexed_file) = index.file(id) else {
                continue;
            };
            let path = &indexed_file.path;
            if !file_mask_allows(&masks, path) {
                continue;
            }
            let file = root.join(path);
            let Some(text) = read_searchable_text(&file) else {
                continue;
            };
            for (index, line) in text.split('\n').enumerate() {
                crate::protocol::cancellation::check()?;
                if matcher.matches(line) {
                    matches.push(SearchMatch {
                        kind: "content".to_string(),
                        path: path.clone(),
                        line: Some(index + 1),
                        preview: line.trim().to_string(),
                        symbol_name: None,
                    });
                    content_matches += 1;
                    if matches.len() >= limit || content_matches >= content_limit {
                        break;
                    }
                }
            }
        }
    }

    Ok(SearchResponse { matches })
}

/// Combines file, content, and multi-language symbol results for Search Everywhere.
pub fn search_everywhere(request: SearchRequest) -> Result<SearchResponse, CoreError> {
    let root = existing_root(&request.root)?;
    let query = request.query.trim().to_string();
    if query.is_empty() {
        return Ok(SearchResponse {
            matches: Vec::new(),
        });
    }
    let rules = VisibilityRules::new(
        request.hidden_directory_names.clone(),
        request.hidden_file_patterns.clone(),
    );
    let index = search_index::get_or_build(&root, &rules)?;
    let index = index
        .read()
        .map_err(|_| CoreError::new(ErrorCode::Unknown, "Search index lock was poisoned"))?;
    let response = search_with_index(&root, &request, &query, &index)?;
    let matcher = Matcher::new(
        &query,
        request.case_sensitive,
        request.whole_words,
        request.regular_expression,
    )?;
    let masks = parse_file_mask(&request.file_mask);
    let symbol_limit = request.max_symbol_results.unwrap_or(50).min(200);
    let mut ranked_types: Vec<(i32, SearchMatch)> = Vec::new();
    let mut ranked_symbols: Vec<(i32, SearchMatch)> = Vec::new();
    if symbol_limit > 0 {
        let allow_fuzzy = !request.regular_expression && !request.whole_words;
        let case_matching = if request.case_sensitive {
            CaseMatching::Respect
        } else {
            CaseMatching::Smart
        };
        let fuzzy_pattern =
            allow_fuzzy.then(|| FuzzyPattern::parse(&query, case_matching, Normalization::Smart));
        let mut fuzzy_matcher = FuzzyMatcher::new(FuzzyConfig::DEFAULT);
        let mut haystack_buf = Vec::new();
        for id in index.all_file_ids() {
            crate::protocol::cancellation::check()?;
            let Some(indexed_file) = index.file(id) else {
                continue;
            };
            if !file_mask_allows(&masks, &indexed_file.path) {
                continue;
            }
            for symbol in index.symbols(id) {
                crate::protocol::cancellation::check()?;
                let score = if matcher.matches(&symbol.name) {
                    100_000 + symbol_match_score(&symbol.name, &query)
                } else if let Some(ref pattern) = fuzzy_pattern {
                    let Some(fuzzy_score) = pattern.score(
                        Utf32Str::new(&symbol.name, &mut haystack_buf),
                        &mut fuzzy_matcher,
                    ) else {
                        continue;
                    };
                    fuzzy_score as i32
                } else {
                    continue;
                };
                let result = search_index::make_symbol_match(symbol, indexed_file.path.clone());
                if result.kind == "type" {
                    ranked_types.push((score, result));
                } else {
                    ranked_symbols.push((score, result));
                }
            }
        }
    }

    let sort_symbols = |items: &mut Vec<(i32, SearchMatch)>| {
        items.sort_by(|left, right| {
            right
                .0
                .cmp(&left.0)
                .then_with(|| {
                    left.1
                        .symbol_name
                        .as_deref()
                        .unwrap_or_default()
                        .len()
                        .cmp(&right.1.symbol_name.as_deref().unwrap_or_default().len())
                })
                .then_with(|| left.1.path.cmp(&right.1.path))
                .then_with(|| left.1.line.cmp(&right.1.line))
        });
    };
    sort_symbols(&mut ranked_types);
    sort_symbols(&mut ranked_symbols);

    let types = ranked_types
        .into_iter()
        .take(symbol_limit)
        .map(|(_, item)| item);
    let symbols = ranked_symbols
        .into_iter()
        .take(symbol_limit)
        .map(|(_, item)| item);

    let (file_matches, other_matches): (Vec<_>, Vec<_>) = response
        .matches
        .into_iter()
        .partition(|value| value.kind == "file");
    let mut matches = Vec::new();
    matches.extend(file_matches);
    matches.extend(types);
    matches.extend(symbols);
    matches.extend(other_matches);
    let total_limit = request.max_results.max(1).min(10_000);
    matches.truncate(total_limit);
    Ok(SearchResponse { matches })
}

fn file_match_score(path: &str, query: &str) -> i32 {
    let file_name = path.rsplit('/').next().unwrap_or(path);
    let file_lower = file_name.to_lowercase();
    let path_lower = path.to_lowercase();
    let query_lower = query.to_lowercase();
    let depth_penalty = path.bytes().filter(|byte| *byte == b'/').count() as i32;
    let base = if file_name == query || path == query {
        1_000
    } else if file_lower == query_lower || path_lower == query_lower {
        950
    } else if file_lower.starts_with(&query_lower) {
        850
    } else if path_lower.ends_with(&format!("/{query_lower}")) {
        800
    } else if file_lower.contains(&query_lower) {
        700
    } else if path_lower.contains(&query_lower) {
        500
    } else {
        300
    };
    base - depth_penalty * 2
}

fn symbol_match_score(name: &str, query: &str) -> i32 {
    let name_lower = name.to_lowercase();
    let query_lower = query.to_lowercase();
    if name == query {
        1_000
    } else if name_lower == query_lower {
        950
    } else if name.starts_with(query) {
        850
    } else if name_lower.starts_with(&query_lower) {
        800
    } else if name_lower.contains(&query_lower) {
        600
    } else {
        300
    }
}

/// Computes per-file replacements without writing any workspace content.
pub fn replace_preview(
    request: ReplacementPreviewRequest,
) -> Result<ReplacementPreviewResponse, CoreError> {
    if request.scope.is_some() {
        return super::scoped_replacement::preview(request);
    }
    let root = existing_root(&request.root)?;
    let query = request.query.trim().to_string();
    if query.is_empty() {
        return Ok(ReplacementPreviewResponse {
            files: Vec::new(),
            status: None,
            issues: Vec::new(),
        });
    }
    let rules = VisibilityRules::new(
        request.hidden_directory_names.clone(),
        request.hidden_file_patterns.clone(),
    );
    let shared_index = search_index::get_or_build(&root, &rules)?;
    let index = shared_index
        .read()
        .map_err(|_| CoreError::new(ErrorCode::Unknown, "Search index lock was poisoned"))?;
    let matcher = Matcher::new(
        &query,
        request.case_sensitive,
        request.whole_words,
        request.regular_expression,
    )?;
    let candidate_ids =
        index.candidate_ids(&query, request.regular_expression, request.case_sensitive);
    let candidate_set = candidate_ids.iter().copied().collect::<HashSet<_>>();
    let paths = if request.paths.is_empty() {
        candidate_ids
            .into_iter()
            .filter_map(|id| index.file(id).map(|file| file.path.clone()))
            .collect::<Vec<_>>()
    } else {
        let mut paths = Vec::new();
        for value in &request.paths {
            let relative = safe_relative_path_string(value)?;
            let include = request.text_overrides.contains_key(&relative)
                || index
                    .id_for_path(&relative)
                    .map(|id| candidate_set.contains(&id))
                    .unwrap_or(true);
            if include {
                paths.push(relative);
            }
        }
        paths
    };
    drop(index);
    let masks = parse_file_mask(&request.file_mask);
    let mut files = Vec::new();
    for path in paths {
        crate::protocol::cancellation::check()?;
        let relative = safe_relative_path_string(&path)?;
        if !file_mask_allows(&masks, &relative) {
            continue;
        }
        let file = root.join(&relative);
        let text = request
            .text_overrides
            .get(&relative)
            .cloned()
            .or_else(|| read_searchable_text(&file));
        let Some(text) = text else { continue };
        let mut matches = Vec::new();
        let mut replaced_lines = Vec::new();
        for (index, line) in text.split('\n').enumerate() {
            crate::protocol::cancellation::check()?;
            let (after, occurrence_count) =
                matcher.replace_with_options(line, &request.replacement, request.preserve_case);
            replaced_lines.push(after.clone());
            if occurrence_count > 0 {
                matches.push(crate::protocol::ReplacementMatch {
                    line: index + 1,
                    before: line.to_string(),
                    after,
                    occurrence_count,
                });
            }
        }
        if !matches.is_empty() {
            files.push(crate::protocol::ReplacementFile {
                path: relative,
                matches,
                replacement_text: replaced_lines.join("\n"),
                source_text: None,
                edits: Vec::new(),
            });
        }
    }
    files.sort_by(|left, right| left.path.cmp(&right.path));
    Ok(ReplacementPreviewResponse {
        files,
        status: None,
        issues: Vec::new(),
    })
}

/// Builds or reuses the search index and reports its current size.
pub fn warm_search_index(
    request: SearchIndexRequest,
) -> Result<SearchIndexStatusResponse, CoreError> {
    let root = existing_root(&request.root)?;
    let rules = VisibilityRules::new(request.hidden_directory_names, request.hidden_file_patterns);
    let index = search_index::get_or_build(&root, &rules)?;
    let index = index
        .read()
        .map_err(|_| CoreError::new(ErrorCode::Unknown, "Search index lock was poisoned"))?;
    let stats = index.stats();
    Ok(SearchIndexStatusResponse {
        file_count: stats.file_count,
        symbol_count: stats.symbol_count,
        posting_count: stats.posting_count,
        rebuilt: false,
    })
}

/// Applies changed paths to a cached index, rebuilding when its rules changed.
pub fn update_search_index(
    request: SearchIndexUpdateRequest,
) -> Result<SearchIndexStatusResponse, CoreError> {
    let root = existing_root(&request.root)?;
    let rules = VisibilityRules::new(request.hidden_directory_names, request.hidden_file_patterns);
    let outcome = search_index::update_paths(&root, &rules, &request.paths);
    let rebuilt = matches!(outcome, UpdateOutcome::RequiresRebuild);
    if rebuilt {
        search_index::invalidate_root(&root);
    }
    let index = search_index::get_or_build(&root, &rules)?;
    let index = index
        .read()
        .map_err(|_| CoreError::new(ErrorCode::Unknown, "Search index lock was poisoned"))?;
    let stats = index.stats();
    Ok(SearchIndexStatusResponse {
        file_count: stats.file_count,
        symbol_count: stats.symbol_count,
        posting_count: stats.posting_count,
        rebuilt: rebuilt || matches!(outcome, UpdateOutcome::NotIndexed),
    })
}

/// Drops the cached index for one validated workspace root.
pub fn invalidate_search_index(request: SearchIndexRequest) -> Result<(), CoreError> {
    let requested_root = PathBuf::from(&request.root);
    let root = search_index::canonicalize_with_missing_components(&requested_root)
        .unwrap_or(requested_root);
    search_index::invalidate_root(&root);
    Ok(())
}

/// Reads one bounded, workspace-contained file as UTF-8 text.
pub fn read_file(request: FileReadRequest) -> Result<FileReadResponse, CoreError> {
    let root = existing_root(&request.root)?;
    let path = safe_relative_path(&root, &request.path)?;
    let metadata = fs::metadata(&path)?;
    if metadata.len() > MAX_OPEN_FILE_SIZE {
        return Err(
            CoreError::new(ErrorCode::ParseFailed, "File is too large to open")
                .with_details("The maximum supported file size is 32 MB"),
        );
    }
    let text = fs::read_to_string(&path).map_err(|error| {
        CoreError::new(ErrorCode::ParseFailed, "File is not valid UTF-8")
            .with_details(error.to_string())
    })?;
    if !is_plain_text(&text) {
        return Err(CoreError::new(
            ErrorCode::ParseFailed,
            "File is not plain text",
        ));
    }
    Ok(FileReadResponse {
        path: relative_path(&path, &root),
        text,
    })
}

/// Replaces one workspace-contained file atomically and refreshes its cached search entry.
pub fn write_file(request: FileWriteRequest) -> Result<FileWriteResponse, CoreError> {
    let root = existing_root(&request.root)?;
    let path = writable_relative_path(&root, &request.path)?;
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    write_file_atomically(&path, request.text.as_bytes()).map_err(|error| {
        CoreError::new(ErrorCode::PermissionDenied, "Could not write file")
            .with_details(error.to_string())
    })?;
    search_index::update_cached_file(&root, &path);
    Ok(FileWriteResponse {
        path: relative_path(&path, &root),
        bytes_written: request.text.len(),
    })
}

static NEXT_ATOMIC_WRITE_SEQ: AtomicU64 = AtomicU64::new(1);

/// Removes a staged temporary file if an atomic write exits before rename succeeds.
struct AtomicTempFileGuard {
    path: PathBuf,
    active: bool,
}

impl AtomicTempFileGuard {
    fn new(path: PathBuf) -> Self {
        Self { path, active: true }
    }

    fn disarm(&mut self) {
        self.active = false;
    }
}

impl Drop for AtomicTempFileGuard {
    fn drop(&mut self) {
        if self.active {
            let _ = fs::remove_file(&self.path);
        }
    }
}

fn write_file_atomically(path: &Path, bytes: &[u8]) -> io::Result<()> {
    write_file_atomically_with_writer(path, |file| file.write_all(bytes))
}

fn write_file_atomically_with_writer<F>(path: &Path, write_contents: F) -> io::Result<()>
where
    F: FnOnce(&mut fs::File) -> io::Result<()>,
{
    let existing_permissions = match fs::symlink_metadata(path) {
        Ok(metadata) => {
            if metadata.file_type().is_symlink() {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "Refusing to overwrite symlink",
                ));
            }
            if metadata.is_dir() {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "Target path is a directory",
                ));
            }
            if metadata.permissions().readonly() {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "Target file is read-only",
                ));
            }
            #[cfg(unix)]
            {
                use std::os::unix::fs::MetadataExt;
                // Refuse hard-linked targets so atomic rename cannot silently
                // diverge aliases or break containment shared outside the workspace.
                if metadata.nlink() > 1 {
                    return Err(io::Error::new(
                        io::ErrorKind::PermissionDenied,
                        "Refusing to overwrite hard-linked file",
                    ));
                }
            }
            Some(metadata.permissions())
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => None,
        Err(error) => return Err(error),
    };

    let parent = path
        .parent()
        .filter(|candidate| !candidate.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    let (mut temp_file, temp_path) = create_unique_temp_file(parent)?;
    let mut cleanup_guard = AtomicTempFileGuard::new(temp_path.clone());

    // Preserve the existing file's mode bits before renaming into place.
    if let Some(permissions) = existing_permissions {
        temp_file.set_permissions(permissions)?;
    }
    write_contents(&mut temp_file)?;
    temp_file.flush()?;
    temp_file.sync_all()?;
    drop(temp_file);

    fs::rename(&temp_path, path)?;
    cleanup_guard.disarm();
    Ok(())
}

fn create_unique_temp_file(parent: &Path) -> io::Result<(fs::File, PathBuf)> {
    let pid = std::process::id();
    for _ in 0..64 {
        let seq = NEXT_ATOMIC_WRITE_SEQ.fetch_add(1, Ordering::Relaxed);
        let candidate = parent.join(format!(".macidea-write-{pid}-{seq}.tmp"));
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.custom_flags(libc::O_NOFOLLOW);
        }
        match options.open(&candidate) {
            Ok(file) => return Ok((file, candidate)),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(error),
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "Could not allocate unique temporary file for atomic write",
    ))
}

/// Effective built-in plus caller-supplied rules for excluding workspace paths.
pub(crate) struct VisibilityRules {
    pub(crate) hidden_directories: Vec<String>,
    pub(crate) hidden_file_patterns: Vec<String>,
}

impl VisibilityRules {
    pub(super) fn new(hidden_directories: Vec<String>, hidden_files: Vec<String>) -> Self {
        let mut directories = BUILT_IN_HIDDEN_DIRECTORIES
            .iter()
            .map(|value| (*value).to_string())
            .collect::<Vec<_>>();
        directories.extend(hidden_directories);
        let mut files = BUILT_IN_HIDDEN_FILE_PATTERNS
            .iter()
            .map(|value| (*value).to_string())
            .collect::<Vec<_>>();
        files.extend(hidden_files);
        Self {
            hidden_directories: normalize(directories),
            hidden_file_patterns: normalize(files),
        }
    }

    pub(crate) fn is_hidden(&self, path: &str, is_directory: bool) -> bool {
        let components = path
            .split('/')
            .filter(|value| !value.is_empty())
            .collect::<Vec<_>>();
        if components.iter().any(|component| {
            self.hidden_directories
                .iter()
                .any(|hidden| hidden.eq_ignore_ascii_case(component))
        }) {
            return true;
        }
        if is_directory {
            return false;
        }
        let last = components.last().copied().unwrap_or_default();
        self.hidden_file_patterns
            .iter()
            .any(|pattern| glob_matches(pattern, last) || glob_matches(pattern, path))
    }
}

fn scan_node(
    path: &Path,
    root: &Path,
    rules: &VisibilityRules,
    files: &mut Vec<String>,
    stamps: &mut Option<search_index::SnapshotStamps>,
) -> Result<WorkspaceNode, CoreError> {
    crate::protocol::cancellation::check()?;
    let metadata = fs::symlink_metadata(path)?;
    let relative = relative_path(path, root);
    let name = path
        .file_name()
        .and_then(|value| value.to_str())
        .unwrap_or("Workspace")
        .to_string();
    if !metadata.is_dir() {
        if let Some(stamps) = stamps {
            stamps
                .files
                .push(super::index_persistence::FileStamp::from_metadata(
                    &metadata,
                ));
        }
        files.push(relative.clone());
        return Ok(WorkspaceNode {
            path: relative,
            name,
            is_directory: false,
            children: None,
        });
    }

    let mut children = fs::read_dir(path)
        .map_err(CoreError::from)?
        .filter_map(Result::ok)
        .filter_map(|entry| {
            let child_path = entry.path();
            let metadata = entry.file_type().ok()?;
            if metadata.is_symlink() {
                return None;
            }
            // Match the index walk's parent-before-child order even for hidden rules.
            if let Some(stamps) = stamps {
                if metadata.is_file() && child_path.file_name() == Some(".gitignore".as_ref()) {
                    stamps.gitignores.push(child_path.clone());
                }
            }
            let child_relative = relative_path(&child_path, root);
            if rules.is_hidden(&child_relative, metadata.is_dir()) {
                return None;
            }
            Some((child_path, metadata.is_dir()))
        })
        .collect::<Vec<_>>();
    children.sort_by(|left, right| {
        right.1.cmp(&left.1).then_with(|| {
            left.0
                .file_name()
                .and_then(|value| value.to_str())
                .unwrap_or_default()
                .to_lowercase()
                .cmp(
                    &right
                        .0
                        .file_name()
                        .and_then(|value| value.to_str())
                        .unwrap_or_default()
                        .to_lowercase(),
                )
        })
    });

    let mut visible_children = Vec::new();
    for (child_path, _) in children {
        crate::protocol::cancellation::check()?;
        if let Ok(child) = scan_node(&child_path, root, rules, files, stamps) {
            visible_children.push(child);
        }
    }
    Ok(WorkspaceNode {
        path: relative,
        name,
        is_directory: true,
        children: Some(visible_children),
    })
}

pub(super) fn existing_root(value: &str) -> Result<PathBuf, CoreError> {
    let path = PathBuf::from(value);
    let metadata = fs::metadata(&path)
        .map_err(|_| CoreError::new(ErrorCode::WorkspaceNotFound, "Workspace does not exist"))?;
    if !metadata.is_dir() {
        return Err(CoreError::new(
            ErrorCode::InvalidRequest,
            "Workspace root must be a directory",
        ));
    }
    path.canonicalize().map_err(CoreError::from)
}

fn safe_relative_path(root: &Path, value: &str) -> Result<PathBuf, CoreError> {
    let relative = Path::new(value);
    if relative.is_absolute() || invalid_relative_path(value) {
        return Err(CoreError::new(
            ErrorCode::InvalidRequest,
            "Path must be relative to the workspace",
        ));
    }
    let path = root.join(relative);
    let canonical = path.canonicalize().map_err(CoreError::from)?;
    if !canonical.starts_with(root) {
        return Err(CoreError::new(
            ErrorCode::PermissionDenied,
            "Path is outside the workspace",
        ));
    }
    Ok(canonical)
}

fn writable_relative_path(root: &Path, value: &str) -> Result<PathBuf, CoreError> {
    let relative = Path::new(value);
    if relative.is_absolute() || invalid_relative_path(value) {
        return Err(CoreError::new(
            ErrorCode::InvalidRequest,
            "Path must be relative to the workspace",
        ));
    }
    let path = root.join(relative);
    if let Some(parent) = path.parent() {
        let mut existing_parent = parent;
        while !existing_parent.exists() {
            existing_parent = existing_parent.parent().ok_or_else(|| {
                CoreError::new(ErrorCode::PermissionDenied, "Path is outside the workspace")
            })?;
        }
        let canonical_parent = existing_parent.canonicalize().map_err(CoreError::from)?;
        if !canonical_parent.starts_with(root) {
            return Err(CoreError::new(
                ErrorCode::PermissionDenied,
                "Path is outside the workspace",
            ));
        }
    }
    if let Ok(metadata) = fs::symlink_metadata(&path) {
        if metadata.file_type().is_symlink() {
            return Err(CoreError::new(
                ErrorCode::PermissionDenied,
                "Path is outside the workspace",
            ));
        }
        let canonical = path.canonicalize().map_err(CoreError::from)?;
        if !canonical.starts_with(root) {
            return Err(CoreError::new(
                ErrorCode::PermissionDenied,
                "Path is outside the workspace",
            ));
        }
    }
    Ok(path)
}

pub(crate) fn relative_path(path: &Path, root: &Path) -> String {
    path.strip_prefix(root)
        .unwrap_or(path)
        .to_string_lossy()
        .replace('\\', "/")
        .trim_matches('/')
        .to_string()
}

fn normalize(values: Vec<String>) -> Vec<String> {
    let mut result = Vec::new();
    for value in values {
        let normalized = value.trim().to_string();
        if normalized.is_empty()
            || result
                .iter()
                .any(|existing: &String| existing.eq_ignore_ascii_case(&normalized))
        {
            continue;
        }
        result.push(normalized);
    }
    result
}

/// Matches IDEA's Preserve Case behavior for literal replacement text.
///
/// All-uppercase matches uppercase the replacement, initial-uppercase matches
/// capitalize it, and camelCase or mixed-case matches leave it unchanged.
fn apply_case_pattern(matched: &str, replacement: &str) -> String {
    let letters = matched.chars().filter(|value| value.is_alphabetic());
    let mut has_lower = false;
    let mut has_upper = false;
    for letter in letters {
        if letter.is_lowercase() {
            has_lower = true;
        } else if letter.is_uppercase() {
            has_upper = true;
        }
    }
    // With no letters there is no case shape to preserve.
    if !has_lower && !has_upper {
        return replacement.to_string();
    }
    // Require multiple letters so a single `F` is not mistaken for SCREAMING_CASE.
    let letter_count = matched
        .chars()
        .filter(|value| value.is_alphabetic())
        .count();
    if has_upper && !has_lower && letter_count > 1 {
        return replacement.to_uppercase();
    }
    let first_is_upper = matched
        .chars()
        .find(|value| value.is_alphabetic())
        .is_some_and(char::is_uppercase);
    if first_is_upper {
        let mut characters = replacement.chars();
        return match characters.next() {
            Some(first) => first.to_uppercase().collect::<String>() + characters.as_str(),
            None => String::new(),
        };
    }
    replacement.to_string()
}

/// Splits a mask list such as `*.java, *.kt`; an empty list disables filtering.
pub(super) fn parse_file_mask(mask: &str) -> Vec<String> {
    mask.split(',')
        .map(|part| part.trim())
        .filter(|part| !part.is_empty())
        .map(|part| part.to_string())
        .collect()
}

/// Matches masks against the file name only and accepts any matching pattern.
pub(super) fn file_mask_allows(masks: &[String], path: &str) -> bool {
    if masks.is_empty() {
        return true;
    }
    let name = path.rsplit('/').next().unwrap_or(path);
    masks.iter().any(|mask| glob_matches(mask, name))
}

fn glob_matches(pattern: &str, value: &str) -> bool {
    let pattern = pattern.to_lowercase().chars().collect::<Vec<_>>();
    let value = value.to_lowercase().chars().collect::<Vec<_>>();
    let mut pattern_index = 0;
    let mut value_index = 0;
    let mut star_index = None;
    let mut star_match = 0;
    while value_index < value.len() {
        if pattern_index < pattern.len()
            && (pattern[pattern_index] == value[value_index] || pattern[pattern_index] == '?')
        {
            pattern_index += 1;
            value_index += 1;
        } else if pattern_index < pattern.len() && pattern[pattern_index] == '*' {
            star_index = Some(pattern_index);
            star_match = value_index;
            pattern_index += 1;
        } else if let Some(star) = star_index {
            pattern_index = star + 1;
            star_match += 1;
            value_index = star_match;
        } else {
            return false;
        }
    }
    while pattern_index < pattern.len() && pattern[pattern_index] == '*' {
        pattern_index += 1;
    }
    pattern_index == pattern.len()
}

/// Literal or regular-expression search semantics compiled for repeated matches.
pub(super) struct Matcher {
    expression: Regex,
    regular_expression: bool,
    whole_words: bool,
    empty_literal: bool,
}

impl Matcher {
    /// Returns bounded byte ranges and replacements using the same matcher as
    /// legacy previews. Coordinates still refer to the unchanged source line.
    pub(super) fn replacement_edits(
        &self,
        text: &str,
        replacement: &str,
        preserve_case: bool,
        max_edits: usize,
        max_bytes: usize,
    ) -> Result<Vec<(usize, usize, String)>, CoreError> {
        let budget_error =
            || CoreError::new(ErrorCode::NotSupported, "Preview output exceeds its budget");
        let mut edits = Vec::new();
        let mut bytes = 0usize;
        for captures in self.expression.captures_iter(text) {
            crate::protocol::cancellation::check()?;
            let matched = captures.get(0).expect("full regex match");
            if !self.accepts_boundaries(text, matched.start(), matched.end()) {
                continue;
            }
            if edits.len() == max_edits {
                return Err(budget_error());
            }
            // Bound capture expansion before allocation. Each replacement byte
            // can contribute at most one capture or literal byte; unmatched
            // captures contribute nothing. Unicode case conversion is bounded
            // separately because it can expand a character to several bytes.
            let multiplier = if self.regular_expression && replacement.contains('$') {
                captures
                    .iter()
                    .flatten()
                    .map(|capture| capture.len())
                    .max()
                    .unwrap_or(0)
                    .max(1)
            } else if !self.regular_expression && preserve_case {
                3
            } else {
                1
            };
            let expansion_bound = replacement
                .len()
                .checked_mul(multiplier)
                .ok_or_else(budget_error)?;
            if bytes
                .checked_add(expansion_bound)
                .ok_or_else(budget_error)?
                > max_bytes
            {
                return Err(budget_error());
            }
            let mut new_text = String::new();
            if self.regular_expression {
                captures.expand(replacement, &mut new_text);
            } else if preserve_case {
                new_text = apply_case_pattern(matched.as_str(), replacement);
            } else {
                new_text.push_str(replacement);
            }
            bytes = bytes.checked_add(new_text.len()).ok_or_else(budget_error)?;
            if bytes > max_bytes {
                return Err(budget_error());
            }
            edits.push((matched.start(), matched.end(), new_text));
        }
        Ok(edits)
    }

    pub(super) fn new(
        query: &str,
        case_sensitive: bool,
        whole_words: bool,
        regular_expression: bool,
    ) -> Result<Self, CoreError> {
        let pattern = if regular_expression {
            query.to_string()
        } else {
            regex::escape(query)
        };
        let expression = RegexBuilder::new(&pattern)
            .case_insensitive(!case_sensitive)
            .build()
            .map_err(|error| {
                CoreError::new(ErrorCode::ParseFailed, "Invalid search expression")
                    .with_details(error.to_string())
            })?;
        Ok(Self {
            expression,
            regular_expression,
            whole_words: whole_words && !regular_expression,
            empty_literal: query.is_empty() && !regular_expression,
        })
    }

    fn matches(&self, text: &str) -> bool {
        if !self.whole_words {
            return self.expression.is_match(text);
        }
        self.expression
            .find_iter(text)
            .any(|matched| self.accepts_boundaries(text, matched.start(), matched.end()))
    }

    fn accepts_boundaries(&self, text: &str, start: usize, end: usize) -> bool {
        !self.whole_words
            || (!text[..start]
                .chars()
                .next_back()
                .is_some_and(is_word_character)
                && !text[end..].chars().next().is_some_and(is_word_character))
    }

    /// Preserve Case applies only to literal replacements. Regex replacements
    /// can contain captures such as `$1`, whose meaning case rewriting breaks.
    fn replace_with_options(
        &self,
        text: &str,
        replacement: &str,
        preserve_case: bool,
    ) -> (String, usize) {
        if self.regular_expression {
            let count = self.expression.find_iter(text).count();
            return (
                self.expression.replace_all(text, replacement).into_owned(),
                count,
            );
        }
        if self.empty_literal {
            return (text.to_string(), 0);
        }
        // Case conversion can expand or contract UTF-8 (for example, İ and K).
        // Regex returns ranges in the original text, never in a lowercased copy.
        // Literal replacements are assembled here so `$1` stays literal text.
        let mut result = String::with_capacity(text.len());
        let mut cursor = 0;
        let mut count = 0;
        for matched in self.expression.find_iter(text) {
            if !self.accepts_boundaries(text, matched.start(), matched.end()) {
                continue;
            }
            result.push_str(&text[cursor..matched.start()]);
            if preserve_case {
                result.push_str(&apply_case_pattern(matched.as_str(), replacement));
            } else {
                result.push_str(replacement);
            }
            cursor = matched.end();
            count += 1;
        }
        result.push_str(&text[cursor..]);
        (result, count)
    }
}

pub(super) fn safe_relative_path_string(value: &str) -> Result<String, CoreError> {
    let path = Path::new(value);
    if path.is_absolute() || invalid_relative_path(value) {
        return Err(CoreError::new(
            ErrorCode::InvalidRequest,
            "Path must be relative to the workspace",
        ));
    }
    Ok(value.replace('\\', "/").trim_matches('/').to_string())
}

/// Classification of a workspace file read during search indexing.
pub(crate) enum FileContentOutcome {
    /// Valid plain UTF-8 text within the index size limit.
    Text(String),
    /// Regular file within the size limit containing invalid UTF-8 or binary bytes.
    Binary,
    /// Unreadable, oversize, symlink, or special file.
    UnreadableOrOversize,
}

pub(crate) fn read_indexed_file_content(path: &Path) -> FileContentOutcome {
    // Search must never follow a link or open a special file. In particular,
    // a FIFO can block the search worker indefinitely when treated like text.
    let Ok(metadata) = fs::symlink_metadata(path) else {
        return FileContentOutcome::UnreadableOrOversize;
    };
    if !metadata.is_file() || metadata.len() > MAX_FILE_SIZE {
        return FileContentOutcome::UnreadableOrOversize;
    }
    let Ok(bytes) = read_regular_file(path, MAX_FILE_SIZE as usize) else {
        return FileContentOutcome::UnreadableOrOversize;
    };
    let Ok(text) = String::from_utf8(bytes) else {
        return FileContentOutcome::Binary;
    };
    if is_plain_text(&text) {
        FileContentOutcome::Text(text)
    } else {
        FileContentOutcome::Binary
    }
}

pub(crate) fn read_searchable_text(path: &Path) -> Option<String> {
    match read_indexed_file_content(path) {
        FileContentOutcome::Text(text) => Some(text),
        FileContentOutcome::Binary | FileContentOutcome::UnreadableOrOversize => None,
    }
}

/// Reads at most the given byte budget from a verified regular file. The native
/// nonblocking open prevents a path swapped to a FIFO from capturing a worker.
pub(super) fn read_regular_file(path: &Path, limit: usize) -> Result<Vec<u8>, CoreError> {
    if !fs::symlink_metadata(path)?.is_file() {
        return Err(CoreError::new(
            ErrorCode::InvalidRequest,
            "Preview target must be a regular file",
        ));
    }
    let mut options = fs::OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        // Recheck the opened descriptor; pathname metadata cannot close the
        // race between validation and opening a special file or final symlink.
        options.custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW);
    }
    let file = options.open(path)?;
    let metadata = file.metadata()?;
    if !metadata.is_file() {
        return Err(CoreError::new(
            ErrorCode::InvalidRequest,
            "Preview target must be a regular file",
        ));
    }
    if metadata.len() > limit as u64 {
        return Err(CoreError::new(
            ErrorCode::NotSupported,
            "Preview target exceeds the file size limit",
        ));
    }
    let mut bytes = Vec::new();
    file.take(limit.saturating_add(1) as u64)
        .read_to_end(&mut bytes)?;
    if bytes.len() > limit {
        return Err(CoreError::new(
            ErrorCode::NotSupported,
            "Preview target exceeds the file size limit",
        ));
    }
    Ok(bytes)
}

pub(crate) fn is_plain_text(text: &str) -> bool {
    text.chars().all(|character| {
        let value = character as u32;
        value != 0 && !(value < 0x09 || (value > 0x0D && value < 0x20) || value == 0x7F)
    })
}

fn is_word_character(character: char) -> bool {
    character.is_ascii_alphanumeric() || character == '_' || character == '$'
}

#[cfg(test)]
mod atomic_write_tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    static NEXT_TEST_DIR_ID: AtomicU64 = AtomicU64::new(1);

    struct TempDirGuard(PathBuf);

    impl TempDirGuard {
        fn new(label: &str) -> Self {
            let seq = NEXT_TEST_DIR_ID.fetch_add(1, Ordering::Relaxed);
            let dir = std::env::temp_dir().join(format!(
                "macidea-atomic-write-{label}-{}-{seq}",
                std::process::id()
            ));
            let _ = fs::remove_dir_all(&dir);
            fs::create_dir_all(&dir).expect("create temp workspace");
            Self(dir)
        }
    }

    impl Drop for TempDirGuard {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn temp_entries(dir: &Path) -> Vec<String> {
        fs::read_dir(dir)
            .expect("list temp dir")
            .filter_map(Result::ok)
            .map(|entry| entry.file_name().to_string_lossy().into_owned())
            .filter(|name| name.starts_with(".macidea-write-"))
            .collect()
    }

    #[test]
    fn write_file_atomically_overwrites_preserves_permissions_and_cleans_temp_files() {
        let dir = TempDirGuard::new("overwrite-perms");
        let target = dir.0.join("script.sh");
        fs::write(&target, "#!/bin/sh\necho old\n").expect("seed file");

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&target, fs::Permissions::from_mode(0o750))
                .expect("set custom executable permissions");
        }

        let response = write_file(FileWriteRequest {
            root: dir.0.to_string_lossy().into_owned(),
            path: "script.sh".to_string(),
            text: "#!/bin/sh\necho updated\n".to_string(),
        })
        .expect("atomic overwrite should succeed");

        assert_eq!(response.path, "script.sh");
        assert_eq!(response.bytes_written, "#!/bin/sh\necho updated\n".len());
        assert_eq!(
            fs::read_to_string(&target).expect("read overwritten file"),
            "#!/bin/sh\necho updated\n"
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(&target)
                .expect("read metadata")
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(
                mode, 0o750,
                "atomic overwrite must preserve existing file permissions"
            );
        }
        assert!(
            temp_entries(&dir.0).is_empty(),
            "no temporary files should remain after atomic rename"
        );
    }

    #[test]
    fn write_file_error_cleans_up_temp_file_and_preserves_original_content() {
        let dir = TempDirGuard::new("error-cleanup");
        let target = dir.0.join("important.txt");
        fs::write(&target, "original-content").expect("seed original file");

        // Simulate an I/O failure mid-write: the original file must stay intact
        // and the temporary file created in the same directory must be removed.
        let error = write_file_atomically_with_writer(&target, |file| {
            file.write_all(b"partial-bytes")?;
            Err(io::Error::other("simulated disk full"))
        })
        .expect_err("simulated write error must fail");
        assert!(error.to_string().contains("simulated disk full"));
        assert_eq!(
            fs::read_to_string(&target).expect("original file must remain untouched"),
            "original-content"
        );
        assert!(
            temp_entries(&dir.0).is_empty(),
            "failed atomic write must remove temporary staging file"
        );

        // Overwriting a directory target must also fail cleanly without leaking temps.
        let subdir = dir.0.join("existing-dir");
        fs::create_dir(&subdir).expect("create subdir");
        let dir_error = write_file(FileWriteRequest {
            root: dir.0.to_string_lossy().into_owned(),
            path: "existing-dir".to_string(),
            text: "nope".to_string(),
        })
        .expect_err("directory target must fail");
        assert!(matches!(dir_error.code, ErrorCode::PermissionDenied));
        assert!(temp_entries(&dir.0).is_empty());

        // Writing over a read-only file must reject and preserve original bytes.
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let readonly = dir.0.join("readonly.txt");
            fs::write(&readonly, "locked").expect("seed readonly");
            fs::set_permissions(&readonly, fs::Permissions::from_mode(0o444))
                .expect("mark readonly");
            let ro_error = write_file(FileWriteRequest {
                root: dir.0.to_string_lossy().into_owned(),
                path: "readonly.txt".to_string(),
                text: "clobber".to_string(),
            })
            .expect_err("readonly target must be rejected");
            assert!(matches!(ro_error.code, ErrorCode::PermissionDenied));
            assert_eq!(
                fs::read_to_string(&readonly).expect("read readonly"),
                "locked"
            );
            assert!(temp_entries(&dir.0).is_empty());
            // Restore write bit so TempDirGuard cleanup always succeeds.
            let _ = fs::set_permissions(&readonly, fs::Permissions::from_mode(0o644));

            // Hard-linked targets must be rejected so atomic rename never diverges aliases.
            let linked_a = dir.0.join("linked_a.txt");
            let linked_b = dir.0.join("linked_b.txt");
            fs::write(&linked_a, "shared").expect("seed hard-link source");
            fs::hard_link(&linked_a, &linked_b).expect("create hard link");
            let hl_error = write_file(FileWriteRequest {
                root: dir.0.to_string_lossy().into_owned(),
                path: "linked_b.txt".to_string(),
                text: "diverged".to_string(),
            })
            .expect_err("hard-linked target must be rejected");
            assert!(matches!(hl_error.code, ErrorCode::PermissionDenied));
            assert_eq!(fs::read_to_string(&linked_a).unwrap(), "shared");
            assert_eq!(fs::read_to_string(&linked_b).unwrap(), "shared");
            assert!(temp_entries(&dir.0).is_empty());
        }
    }
}
