//! Structured-data analysis, folding, formatting, conversion, and navigation for
//! JSON/JSONC, YAML, XML, and TOML buffers powered by mature Rust parsers.

use crate::protocol::{CoreError, ErrorCode, JavaFoldRegionResponse};
use jsonc_parser::ast::{Array as JsonArray, Object as JsonObject, Value as JsonAstValue};
use jsonc_parser::common::Ranged;
use jsonc_parser::{parse_to_ast, CollectOptions, CommentCollectionStrategy, ParseOptions};
use roxmltree::{Document as XmlDocument, Node as XmlNode, ParsingOptions as XmlParsingOptions};
use saphyr_parser::{Event as YamlEvent, Parser as YamlParser};
use serde::{Deserialize, Serialize};
use serde_json::{Map as JsonMap, Value as SerdeJsonValue};
use std::collections::BTreeMap;
use toml_edit::{Document as TomlImDocument, DocumentMut as TomlDocument, Item as TomlItem};

/// Supported offline structured-data file formats.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum StructuredFormat {
    Json,
    Jsonl,
    Yaml,
    Xml,
    Toml,
}

impl StructuredFormat {
    /// Detects the structured format from a file path or filename extension.
    pub(crate) fn from_path(path: &str) -> Option<Self> {
        let file_name = path.rsplit('/').next().unwrap_or(path);
        let lower_name = file_name.to_ascii_lowercase();
        if lower_name == "cargo.lock" {
            return Some(Self::Toml);
        }
        let ext = file_name.rsplit('.').next()?.to_ascii_lowercase();
        match ext.as_str() {
            "json" | "jsonc" | "json5" | "arb" | "geojson" => Some(Self::Json),
            "jsonl" | "ndjson" => Some(Self::Jsonl),
            "yaml" | "yml" => Some(Self::Yaml),
            "xml" | "svg" | "plist" | "xsd" | "pom" | "wsdl" | "xsl" | "xslt" | "xaml"
            | "xhtml" | "csproj" | "vbproj" | "fsproj" => Some(Self::Xml),
            "toml" => Some(Self::Toml),
            _ => None,
        }
    }

    fn as_str(self) -> &'static str {
        match self {
            Self::Json => "json",
            Self::Jsonl => "jsonl",
            Self::Yaml => "yaml",
            Self::Xml => "xml",
            Self::Toml => "toml",
        }
    }
}

fn default_true() -> bool {
    true
}

/// Request payload for `editor.structuredInspect`.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StructuredInspectRequest {
    /// File path or filename used to infer the structured format.
    pub path: String,
    /// Full UTF-8 buffer contents.
    pub source: String,
    /// Zero-based caret line.
    #[serde(default)]
    pub line: usize,
    /// Zero-based caret UTF-16 column.
    #[serde(default)]
    pub utf16_column: usize,
    /// Whether to populate the hierarchical `outline` tree. Defaults to `true` for
    /// backward compatibility; diagnostics-only callers pass `false` to skip tree construction.
    #[serde(default = "default_true")]
    pub include_outline: bool,
}

/// One offline syntax diagnostic produced by the structured parser.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StructuredDiagnostic {
    pub line: usize,
    pub utf16_column: usize,
    pub end_line: usize,
    pub end_utf16_column: usize,
    pub severity: String,
    pub message: String,
}

/// One hierarchical outline node for Structure (`Cmd+7` / `Cmd+F12`) and breadcrumbs.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StructuredOutlineItem {
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    pub kind: String,
    pub path: String,
    pub line: usize,
    pub utf16_column: usize,
    pub end_line: usize,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub children: Vec<StructuredOutlineItem>,
}

/// UTF-16 character range `(start, length)` in the editor buffer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StructuredUtf16Range {
    pub start: usize,
    pub length: usize,
}

/// Response payload returned by `editor.structuredInspect`.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StructuredInspectResponse {
    pub format: String,
    pub diagnostics: Vec<StructuredDiagnostic>,
    pub outline: Vec<StructuredOutlineItem>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path_at_cursor: Option<String>,
    /// Enclosing AST ranges ordered from innermost to outermost for Extend/Shrink Selection.
    pub selection_stack: Vec<StructuredUtf16Range>,
    /// Matching opening/closing XML tag UTF-16 range when cursor sits on a tag name.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub matching_tag_range: Option<StructuredUtf16Range>,
}

/// Request payload for `editor.structuredTransform`.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StructuredTransformRequest {
    pub path: String,
    pub source: String,
    /// Action: `format`, `minify`, `sortKeys`, `toJson`, `toYaml`, or `toToml`.
    pub action: String,
    /// Optional indentation width (defaults to 2 spaces).
    #[serde(default)]
    pub indent_width: Option<usize>,
}

/// Response payload returned by `editor.structuredTransform`.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StructuredTransformResponse {
    pub text: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target_extension: Option<String>,
}

/// Byte/UTF-16 line index used for exact span conversions across all parsers.
struct OffsetTable<'a> {
    source: &'a str,
    starts: Vec<(usize, usize)>,
}

impl<'a> OffsetTable<'a> {
    fn new(source: &'a str) -> Self {
        let mut starts = Vec::with_capacity(source.len() / 32 + 2);
        starts.push((0, 0));
        let mut utf16 = 0usize;
        for (byte_idx, ch) in source.char_indices() {
            utf16 += ch.len_utf16();
            if ch == '\n' {
                starts.push((byte_idx + 1, utf16));
            }
        }
        if starts.last().map(|&(b, _)| b) != Some(source.len()) {
            starts.push((source.len(), utf16));
        }
        Self { source, starts }
    }

    fn line_count(&self) -> usize {
        self.starts.len().saturating_sub(1)
    }

    /// Resolves a byte offset to its zero-based line index via binary search without
    /// scanning the line slice for a UTF-16 column.
    fn byte_to_line(&self, byte_offset: usize) -> usize {
        let clamped = byte_offset.min(self.source.len());
        let count = self.line_count();
        if count == 0 {
            return 0;
        }
        match self.starts[..count].binary_search_by_key(&clamped, |&(b, _)| b) {
            Ok(idx) => idx,
            Err(idx) => idx.saturating_sub(1),
        }
    }

    fn byte_to_line_utf16(&self, byte_offset: usize) -> (usize, usize) {
        let clamped = byte_offset.min(self.source.len());
        if self.line_count() == 0 {
            return (0, 0);
        }
        let line = self.byte_to_line(clamped);
        let line_byte_start = self.starts[line].0;
        let slice = self.source.get(line_byte_start..clamped).unwrap_or("");
        let col = slice.encode_utf16().count();
        (line, col)
    }

    fn byte_to_utf16(&self, byte_offset: usize) -> usize {
        let (line, col) = self.byte_to_line_utf16(byte_offset);
        self.starts.get(line).map(|&(_, u)| u).unwrap_or(0) + col
    }

    fn line_utf16_to_byte(&self, line: usize, utf16_col: usize) -> usize {
        if self.line_count() == 0 {
            return 0;
        }
        let clamped_line = line.min(self.line_count() - 1);
        let start = self.starts[clamped_line].0;
        let end = self.starts[clamped_line + 1].0;
        let slice = &self.source[start..end];
        let mut acc_u16 = 0usize;
        for (rel_byte, ch) in slice.char_indices() {
            if acc_u16 >= utf16_col {
                return start + rel_byte;
            }
            acc_u16 += ch.len_utf16();
        }
        end
    }

    fn make_delimited_fold(
        &self,
        kind: &str,
        start_line: usize,
        end_line: usize,
        summary: Option<String>,
    ) -> Option<JavaFoldRegionResponse> {
        if end_line <= start_line || end_line >= self.line_count() {
            return None;
        }
        let hidden_start = self.starts[start_line + 1].1;
        let hidden_end = self.starts[end_line].1;
        if hidden_end <= hidden_start {
            return None;
        }
        Some(JavaFoldRegionResponse {
            kind: kind.to_string(),
            start_line,
            end_line,
            hidden_start,
            hidden_length: hidden_end - hidden_start,
            summary,
        })
    }

    fn make_inclusive_fold(
        &self,
        kind: &str,
        start_line: usize,
        end_line: usize,
        summary: Option<String>,
    ) -> Option<JavaFoldRegionResponse> {
        if end_line <= start_line || end_line >= self.line_count() {
            return None;
        }
        let hidden_start = self.starts[start_line + 1].1;
        let hidden_end = self.starts[end_line + 1].1;
        if hidden_end <= hidden_start {
            return None;
        }
        Some(JavaFoldRegionResponse {
            kind: kind.to_string(),
            start_line,
            end_line,
            hidden_start,
            hidden_length: hidden_end - hidden_start,
            summary,
        })
    }

    fn range_from_bytes(&self, start: usize, end: usize) -> StructuredUtf16Range {
        let u_start = self.byte_to_utf16(start);
        let u_end = self.byte_to_utf16(end.max(start));
        StructuredUtf16Range {
            start: u_start,
            length: u_end.saturating_sub(u_start),
        }
    }
}

/// Computes structured fold regions with semantic summaries when `path` matches
/// JSON/JSONC, YAML, XML, or TOML. Returns `None` for non-structured languages.
pub(crate) fn fold_regions(path: &str, source: &str) -> Option<Vec<JavaFoldRegionResponse>> {
    let format = StructuredFormat::from_path(path)?;
    if source.is_empty() {
        return Some(Vec::new());
    }
    let table = OffsetTable::new(source);
    let regions = match format {
        StructuredFormat::Json => json_folds(source, &table),
        StructuredFormat::Jsonl => Vec::new(),
        StructuredFormat::Yaml => yaml_folds(source, &table),
        StructuredFormat::Xml => xml_folds(source, &table),
        StructuredFormat::Toml => toml_folds(source, &table),
    };
    Some(regions)
}

/// Inspects a structured buffer for offline diagnostics, outline, path at cursor,
/// AST selection stack, and matching XML tag ranges.
pub(crate) fn inspect(request: StructuredInspectRequest) -> StructuredInspectResponse {
    let Some(format) = StructuredFormat::from_path(&request.path) else {
        return StructuredInspectResponse {
            format: "unsupported".to_string(),
            diagnostics: Vec::new(),
            outline: Vec::new(),
            path_at_cursor: None,
            selection_stack: Vec::new(),
            matching_tag_range: None,
        };
    };
    let table = OffsetTable::new(&request.source);
    let cursor_byte = table.line_utf16_to_byte(request.line, request.utf16_column);
    let include_outline = request.include_outline;
    match format {
        StructuredFormat::Json => {
            inspect_json(&request.source, &table, cursor_byte, include_outline)
        }
        StructuredFormat::Jsonl => {
            inspect_jsonl(&request.source, &table, cursor_byte, include_outline)
        }
        StructuredFormat::Yaml => {
            inspect_yaml(&request.source, &table, cursor_byte, include_outline)
        }
        StructuredFormat::Xml => inspect_xml(&request.source, &table, cursor_byte, include_outline),
        StructuredFormat::Toml => {
            inspect_toml(&request.source, &table, cursor_byte, include_outline)
        }
    }
}

/// Formats, minifies, sorts keys, or converts a structured document between JSON,
/// YAML, XML, and TOML.
pub(crate) fn transform(
    request: StructuredTransformRequest,
) -> Result<StructuredTransformResponse, CoreError> {
    let format = StructuredFormat::from_path(&request.path).ok_or_else(|| {
        CoreError::new(
            ErrorCode::InvalidRequest,
            "Structured transform only supports JSON, YAML, XML, and TOML files",
        )
    })?;
    let indent = request.indent_width.unwrap_or(2).clamp(1, 8);
    match request.action.as_str() {
        "format" => {
            let text = format_structured(format, &request.source, indent)?;
            Ok(StructuredTransformResponse {
                text,
                target_extension: None,
            })
        }
        "minify" => {
            let text = minify_structured(format, &request.source)?;
            Ok(StructuredTransformResponse {
                text,
                target_extension: None,
            })
        }
        "sortKeys" => {
            let text = sort_keys_structured(format, &request.source, indent)?;
            Ok(StructuredTransformResponse {
                text,
                target_extension: None,
            })
        }
        "toJson" => {
            let value = parse_to_serde_value(format, &request.source)?;
            let text = format_json_value(&value, indent)?;
            Ok(StructuredTransformResponse {
                text,
                target_extension: Some("json".to_string()),
            })
        }
        "toYaml" => {
            let value = parse_to_serde_value(format, &request.source)?;
            let text = serde_yaml_ng::to_string(&value).map_err(|err| {
                CoreError::new(ErrorCode::ParseFailed, format!("YAML export failed: {err}"))
            })?;
            Ok(StructuredTransformResponse {
                text,
                target_extension: Some("yaml".to_string()),
            })
        }
        "toToml" => {
            let value = parse_to_serde_value(format, &request.source)?;
            let text = toml::to_string_pretty(&value).map_err(|err| {
                CoreError::new(
                    ErrorCode::ParseFailed,
                    format!("TOML export requires an object root without null values: {err}"),
                )
            })?;
            Ok(StructuredTransformResponse {
                text,
                target_extension: Some("toml".to_string()),
            })
        }
        other => Err(CoreError::new(
            ErrorCode::InvalidRequest,
            format!("Unknown structured transform action: {other}"),
        )),
    }
}

// MARK: - JSON / JSONC

fn json_parse_options() -> ParseOptions {
    ParseOptions {
        allow_comments: true,
        allow_trailing_commas: true,
        allow_loose_object_property_names: true,
        ..ParseOptions::default()
    }
}

fn json_folds(source: &str, table: &OffsetTable<'_>) -> Vec<JavaFoldRegionResponse> {
    let mut regions = Vec::new();
    let collect = CollectOptions {
        comments: CommentCollectionStrategy::Separate,
        tokens: false,
    };
    if let Ok(result) = parse_to_ast(source, &collect, &json_parse_options()) {
        if let Some(comments) = result.comments {
            let mut single_line_comment_lines: Vec<usize> = Vec::new();
            for group in comments.values() {
                for comment in group.iter() {
                    let span = comment.range();
                    let start_line = table.byte_to_line(span.start);
                    let end_line = table.byte_to_line(span.end.saturating_sub(1));
                    if end_line > start_line {
                        if let Some(region) = table.make_inclusive_fold(
                            "comment",
                            start_line,
                            end_line,
                            Some("/* … */".to_string()),
                        ) {
                            regions.push(region);
                        }
                    } else if table.source[span.start..span.end]
                        .trim_start()
                        .starts_with("//")
                    {
                        single_line_comment_lines.push(start_line);
                    }
                }
            }
            collect_consecutive_line_comment_folds(
                &mut single_line_comment_lines,
                table,
                "//",
                &mut regions,
            );
        }
        if let Some(value) = result.value {
            collect_json_value_folds(&value, table, &mut regions);
        }
        return regions;
    }
    // Fallback delimiter scanner for partially edited invalid JSON buffers.
    scan_json_fallback_folds(source, table)
}

fn collect_consecutive_line_comment_folds(
    lines: &mut [usize],
    table: &OffsetTable<'_>,
    prefix: &str,
    regions: &mut Vec<JavaFoldRegionResponse>,
) {
    lines.sort_unstable();
    let mut run_start: Option<usize> = None;
    let mut run_end = 0usize;
    for &line in lines.iter() {
        match run_start {
            None => {
                run_start = Some(line);
                run_end = line;
            }
            Some(start) if line <= run_end + 1 => {
                run_end = line;
                let _ = start;
            }
            Some(start) => {
                if run_end > start {
                    let count = run_end - start + 1;
                    if let Some(region) = table.make_inclusive_fold(
                        "comment",
                        start,
                        run_end,
                        Some(format!("{prefix} … ({count} lines)")),
                    ) {
                        regions.push(region);
                    }
                }
                run_start = Some(line);
                run_end = line;
            }
        }
    }
    if let Some(start) = run_start {
        if run_end > start {
            let count = run_end - start + 1;
            if let Some(region) = table.make_inclusive_fold(
                "comment",
                start,
                run_end,
                Some(format!("{prefix} … ({count} lines)")),
            ) {
                regions.push(region);
            }
        }
    }
}

fn collect_json_value_folds(
    value: &JsonAstValue<'_>,
    table: &OffsetTable<'_>,
    regions: &mut Vec<JavaFoldRegionResponse>,
) {
    match value {
        JsonAstValue::Object(obj) => {
            let span = obj.range();
            let start_line = table.byte_to_line(span.start);
            let end_line = table.byte_to_line(span.end.saturating_sub(1));
            let count = obj.properties.len();
            let summary = if count == 1 {
                "{ 1 key }".to_string()
            } else {
                format!("{{ {count} keys }}")
            };
            if let Some(region) =
                table.make_delimited_fold("object", start_line, end_line, Some(summary))
            {
                regions.push(region);
            }
            for prop in &obj.properties {
                collect_json_value_folds(&prop.value, table, regions);
            }
        }
        JsonAstValue::Array(arr) => {
            let span = arr.range();
            let start_line = table.byte_to_line(span.start);
            let end_line = table.byte_to_line(span.end.saturating_sub(1));
            let count = arr.elements.len();
            let summary = if count == 1 {
                "[ 1 item ]".to_string()
            } else {
                format!("[ {count} items ]")
            };
            if let Some(region) =
                table.make_delimited_fold("array", start_line, end_line, Some(summary))
            {
                regions.push(region);
            }
            for elem in &arr.elements {
                collect_json_value_folds(elem, table, regions);
            }
        }
        _ => {}
    }
}

fn scan_json_fallback_folds(source: &str, table: &OffsetTable<'_>) -> Vec<JavaFoldRegionResponse> {
    let mut regions = Vec::new();
    let bytes = source.as_bytes();
    let mut stack: Vec<(u8, usize)> = Vec::new();
    let mut i = 0usize;
    while i < bytes.len() {
        match bytes[i] {
            b'"' => {
                i += 1;
                while i < bytes.len() {
                    if bytes[i] == b'\\' {
                        i += 2;
                        continue;
                    }
                    if bytes[i] == b'"' {
                        i += 1;
                        break;
                    }
                    i += 1;
                }
            }
            b'/' if bytes.get(i + 1) == Some(&b'/') => {
                i += 2;
                while i < bytes.len() && bytes[i] != b'\n' {
                    i += 1;
                }
            }
            b'/' if bytes.get(i + 1) == Some(&b'*') => {
                i += 2;
                while i + 1 < bytes.len() && !(bytes[i] == b'*' && bytes[i + 1] == b'/') {
                    i += 1;
                }
                i = (i + 2).min(bytes.len());
            }
            b'{' | b'[' => {
                let line = table.byte_to_line(i);
                stack.push((bytes[i], line));
                i += 1;
            }
            b'}' | b']' => {
                let expected = if bytes[i] == b'}' { b'{' } else { b'[' };
                if let Some((open, start_line)) = stack.pop() {
                    if open == expected {
                        let end_line = table.byte_to_line(i);
                        let (kind, summary) = if open == b'{' {
                            ("object", "{ … }")
                        } else {
                            ("array", "[ … ]")
                        };
                        if let Some(region) = table.make_delimited_fold(
                            kind,
                            start_line,
                            end_line,
                            Some(summary.to_string()),
                        ) {
                            regions.push(region);
                        }
                    }
                }
                i += 1;
            }
            _ => i += 1,
        }
    }
    regions
}

fn inspect_jsonl(
    source: &str,
    table: &OffsetTable<'_>,
    cursor_byte: usize,
    include_outline: bool,
) -> StructuredInspectResponse {
    let mut diagnostics = Vec::new();
    let mut outline = Vec::new();
    let mut path_at_cursor = None;
    let mut selection_stack = Vec::new();
    let mut record_index = 0usize;

    for line_idx in 0..table.line_count() {
        let (line_start_byte, line_start_u16) = table.starts[line_idx];
        let (line_end_byte, _) = table.starts[line_idx + 1];
        let raw_line = &source[line_start_byte..line_end_byte];
        let trimmed_line = raw_line.trim_end_matches(['\r', '\n']);
        if trimmed_line.trim().is_empty() {
            continue;
        }
        let line_table = OffsetTable::new(trimmed_line);
        let record_prefix = format!("$[{record_index}]");
        let cursor_on_line = cursor_byte >= line_start_byte && cursor_byte <= line_end_byte;

        match parse_to_ast(
            trimmed_line,
            &CollectOptions::default(),
            &json_parse_options(),
        ) {
            Ok(result) => {
                if let Some(root) = result.value {
                    if include_outline && outline.len() < 512 {
                        let (kind, detail, children) = match &root {
                            JsonAstValue::Object(obj) => {
                                let count = obj.properties.len();
                                let detail = if count == 1 {
                                    "{ 1 key }".to_string()
                                } else {
                                    format!("{{ {count} keys }}")
                                };
                                let mut kids = Vec::new();
                                for prop in obj.properties.iter().take(16) {
                                    let prop_key = prop.name.as_str().to_string();
                                    let (_, col) = line_table.byte_to_line_utf16(prop.range.start);
                                    kids.push(StructuredOutlineItem {
                                        name: prop_key.clone(),
                                        detail: None,
                                        kind: "property".to_string(),
                                        path: format!("{record_prefix}.{prop_key}"),
                                        line: line_idx,
                                        utf16_column: col,
                                        end_line: line_idx,
                                        children: Vec::new(),
                                    });
                                }
                                ("object", Some(detail), kids)
                            }
                            JsonAstValue::Array(arr) => {
                                let count = arr.elements.len();
                                let detail = if count == 1 {
                                    "[ 1 item ]".to_string()
                                } else {
                                    format!("[ {count} items ]")
                                };
                                ("array", Some(detail), Vec::new())
                            }
                            _ => (
                                "value",
                                Some(truncate_preview(trimmed_line.trim(), 48)),
                                Vec::new(),
                            ),
                        };
                        let leading_ws = trimmed_line.len() - trimmed_line.trim_start().len();
                        let (_, col) = line_table.byte_to_line_utf16(leading_ws);
                        outline.push(StructuredOutlineItem {
                            name: format!("Record {record_index}"),
                            detail,
                            kind: kind.to_string(),
                            path: record_prefix.clone(),
                            line: line_idx,
                            utf16_column: col,
                            end_line: line_idx,
                            children,
                        });
                    }

                    if cursor_on_line {
                        let rel_cursor = cursor_byte
                            .saturating_sub(line_start_byte)
                            .min(trimmed_line.len());
                        let mut path_segments = vec![record_prefix];
                        let mut rel_byte_ranges = Vec::new();
                        collect_json_cursor_context(
                            &root,
                            rel_cursor,
                            &mut path_segments,
                            &mut rel_byte_ranges,
                        );
                        path_at_cursor = Some(path_segments.join(""));
                        rel_byte_ranges.sort_by_key(|&(s, e)| (e.saturating_sub(s), s));
                        for (s, e) in rel_byte_ranges {
                            let local = line_table.range_from_bytes(s, e);
                            let doc_range = StructuredUtf16Range {
                                start: line_start_u16 + local.start,
                                length: local.length,
                            };
                            if doc_range.length > 0 && !selection_stack.contains(&doc_range) {
                                selection_stack.push(doc_range);
                            }
                        }
                    }
                }
            }
            Err(err) => {
                if diagnostics.len() < 128 {
                    let err_range = err.range();
                    let (_, col) = line_table.byte_to_line_utf16(err_range.start);
                    let (_, end_col) =
                        line_table.byte_to_line_utf16(err_range.end.max(err_range.start + 1));
                    diagnostics.push(StructuredDiagnostic {
                        line: line_idx,
                        utf16_column: col,
                        end_line: line_idx,
                        end_utf16_column: end_col.max(col + 1),
                        severity: "error".to_string(),
                        message: format!("JSONL line {}: {}", line_idx + 1, err.kind()),
                    });
                }
            }
        }
        record_index += 1;
    }

    StructuredInspectResponse {
        format: StructuredFormat::Jsonl.as_str().to_string(),
        diagnostics,
        outline,
        path_at_cursor,
        selection_stack,
        matching_tag_range: None,
    }
}

fn parse_jsonl_records(source: &str) -> Result<Vec<SerdeJsonValue>, CoreError> {
    let mut records = Vec::new();
    for (idx, line) in source.lines().enumerate() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let parsed = jsonc_parser::parse_to_value(trimmed, &json_parse_options())
            .map_err(|err| {
                CoreError::new(
                    ErrorCode::ParseFailed,
                    format!("Invalid JSONL on line {}: {err}", idx + 1),
                )
            })?
            .map(jsonc_to_serde)
            .ok_or_else(|| {
                CoreError::new(
                    ErrorCode::ParseFailed,
                    format!("Empty JSONL record on line {}", idx + 1),
                )
            })?;
        records.push(parsed);
    }
    if records.is_empty() {
        return Err(CoreError::new(
            ErrorCode::ParseFailed,
            "JSONL document has no records",
        ));
    }
    Ok(records)
}

fn format_jsonl_records(records: &[SerdeJsonValue]) -> Result<String, CoreError> {
    let mut out = String::new();
    for record in records {
        let serialized = serde_json::to_string(record).map_err(|err| {
            CoreError::new(
                ErrorCode::ParseFailed,
                format!("JSONL format failed: {err}"),
            )
        })?;
        out.push_str(&serialized);
        out.push('\n');
    }
    Ok(out)
}

const JSON_OUTLINE_MAX_DEPTH: usize = 16;
const JSON_OUTLINE_MAX_NODES: usize = 2_000;

fn inspect_json(
    source: &str,
    table: &OffsetTable<'_>,
    cursor_byte: usize,
    include_outline: bool,
) -> StructuredInspectResponse {
    let mut diagnostics = Vec::new();
    let mut outline = Vec::new();
    let mut path_at_cursor = None;
    let mut selection_stack = Vec::new();

    match parse_to_ast(source, &CollectOptions::default(), &json_parse_options()) {
        Ok(result) => {
            if let Some(root) = result.value {
                if include_outline {
                    let mut remaining_nodes = JSON_OUTLINE_MAX_NODES;
                    outline = json_value_outline(&root, "$", table, 0, &mut remaining_nodes);
                }
                let mut path_segments = vec!["$".to_string()];
                let mut byte_ranges = Vec::new();
                collect_json_cursor_context(
                    &root,
                    cursor_byte,
                    &mut path_segments,
                    &mut byte_ranges,
                );
                if !byte_ranges.is_empty() {
                    path_at_cursor = Some(path_segments.concat());
                    byte_ranges.reverse();
                    selection_stack = byte_ranges
                        .into_iter()
                        .map(|(s, e)| table.range_from_bytes(s, e))
                        .collect();
                }
            }
        }
        Err(error) => {
            let (line, col) = table.byte_to_line_utf16(error.range().start);
            let (end_line, end_col) = table.byte_to_line_utf16(error.range().end);
            diagnostics.push(StructuredDiagnostic {
                line,
                utf16_column: col,
                end_line,
                end_utf16_column: end_col.max(col + 1),
                severity: "error".to_string(),
                message: error.to_string(),
            });
        }
    }

    StructuredInspectResponse {
        format: StructuredFormat::Json.as_str().to_string(),
        diagnostics,
        outline,
        path_at_cursor,
        selection_stack,
        matching_tag_range: None,
    }
}

fn format_json_path_segment(key: &str) -> String {
    let simple = !key.is_empty()
        && key.bytes().enumerate().all(|(idx, b)| {
            b.is_ascii_alphabetic() || b == b'_' || (idx > 0 && b.is_ascii_digit())
        });
    if simple {
        format!(".{key}")
    } else {
        let escaped = key.replace('\\', "\\\\").replace('\'', "\\'");
        format!("['{escaped}']")
    }
}

fn json_value_outline(
    value: &JsonAstValue<'_>,
    base_path: &str,
    table: &OffsetTable<'_>,
    depth: usize,
    remaining_nodes: &mut usize,
) -> Vec<StructuredOutlineItem> {
    if depth >= JSON_OUTLINE_MAX_DEPTH || *remaining_nodes == 0 {
        return Vec::new();
    }
    match value {
        JsonAstValue::Object(obj) => {
            json_object_outline(obj, base_path, table, depth, remaining_nodes)
        }
        JsonAstValue::Array(arr) => {
            json_array_outline(arr, base_path, table, depth, remaining_nodes)
        }
        _ => Vec::new(),
    }
}

fn json_object_outline(
    obj: &JsonObject<'_>,
    base_path: &str,
    table: &OffsetTable<'_>,
    depth: usize,
    remaining_nodes: &mut usize,
) -> Vec<StructuredOutlineItem> {
    // Enforce both recursion depth and a global node budget so deeply nested
    // or wide JSON schemas never produce unbounded outline trees over FFI.
    if depth >= JSON_OUTLINE_MAX_DEPTH || *remaining_nodes == 0 {
        return Vec::new();
    }
    let mut items = Vec::new();
    for prop in obj.properties.iter().take(500) {
        if *remaining_nodes == 0 {
            break;
        }
        *remaining_nodes -= 1;
        let name = prop.name.as_str().to_string();
        let path = format!("{base_path}{}", format_json_path_segment(&name));
        let span = prop.range();
        let (line, col) = table.byte_to_line_utf16(span.start);
        let end_line = table.byte_to_line(span.end.saturating_sub(1));
        let (kind, detail, children) = match &prop.value {
            JsonAstValue::Object(inner) => (
                "object",
                Some(format!("{{ {} }}", inner.properties.len())),
                json_object_outline(inner, &path, table, depth + 1, remaining_nodes),
            ),
            JsonAstValue::Array(inner) => (
                "array",
                Some(format!("[ {} ]", inner.elements.len())),
                json_array_outline(inner, &path, table, depth + 1, remaining_nodes),
            ),
            JsonAstValue::StringLit(s) => {
                ("string", Some(truncate_preview(&s.value, 40)), Vec::new())
            }
            JsonAstValue::NumberLit(n) => ("number", Some(n.value.to_string()), Vec::new()),
            JsonAstValue::BooleanLit(b) => ("boolean", Some(b.value.to_string()), Vec::new()),
            JsonAstValue::NullKeyword(_) => ("null", Some("null".to_string()), Vec::new()),
        };
        items.push(StructuredOutlineItem {
            name,
            detail,
            kind: kind.to_string(),
            path,
            line,
            utf16_column: col,
            end_line,
            children,
        });
    }
    items
}

fn json_array_outline(
    arr: &JsonArray<'_>,
    base_path: &str,
    table: &OffsetTable<'_>,
    depth: usize,
    remaining_nodes: &mut usize,
) -> Vec<StructuredOutlineItem> {
    if depth >= JSON_OUTLINE_MAX_DEPTH || *remaining_nodes == 0 {
        return Vec::new();
    }
    let mut items = Vec::new();
    for (idx, elem) in arr.elements.iter().enumerate().take(200) {
        if *remaining_nodes == 0 {
            break;
        }
        let path = format!("{base_path}[{idx}]");
        let span = elem.range();
        let item = match elem {
            JsonAstValue::Object(inner) => {
                *remaining_nodes -= 1;
                let (line, col) = table.byte_to_line_utf16(span.start);
                let end_line = table.byte_to_line(span.end.saturating_sub(1));
                Some(StructuredOutlineItem {
                    name: format!("[{idx}]"),
                    detail: Some(format!("{{ {} }}", inner.properties.len())),
                    kind: "object".to_string(),
                    path: path.clone(),
                    line,
                    utf16_column: col,
                    end_line,
                    children: json_object_outline(inner, &path, table, depth + 1, remaining_nodes),
                })
            }
            JsonAstValue::Array(inner) => {
                *remaining_nodes -= 1;
                let (line, col) = table.byte_to_line_utf16(span.start);
                let end_line = table.byte_to_line(span.end.saturating_sub(1));
                Some(StructuredOutlineItem {
                    name: format!("[{idx}]"),
                    detail: Some(format!("[ {} ]", inner.elements.len())),
                    kind: "array".to_string(),
                    path: path.clone(),
                    line,
                    utf16_column: col,
                    end_line,
                    children: json_array_outline(inner, &path, table, depth + 1, remaining_nodes),
                })
            }
            _ => None,
        };
        if let Some(node) = item {
            items.push(node);
        }
    }
    items
}

fn collect_json_cursor_context(
    value: &JsonAstValue<'_>,
    cursor: usize,
    path_segments: &mut Vec<String>,
    ranges: &mut Vec<(usize, usize)>,
) -> bool {
    let span = value.range();
    if cursor < span.start || cursor > span.end {
        return false;
    }
    ranges.push((span.start, span.end));
    match value {
        JsonAstValue::Object(obj) => {
            for prop in &obj.properties {
                let prop_span = prop.range();
                if cursor >= prop_span.start && cursor <= prop_span.end {
                    path_segments.push(format_json_path_segment(prop.name.as_str()));
                    ranges.push((prop_span.start, prop_span.end));
                    let name_span = prop.name.range();
                    if cursor >= name_span.start && cursor <= name_span.end {
                        ranges.push((name_span.start, name_span.end));
                    } else {
                        collect_json_cursor_context(&prop.value, cursor, path_segments, ranges);
                    }
                    break;
                }
            }
        }
        JsonAstValue::Array(arr) => {
            for (idx, elem) in arr.elements.iter().enumerate() {
                let elem_span = elem.range();
                if cursor >= elem_span.start && cursor <= elem_span.end {
                    path_segments.push(format!("[{idx}]"));
                    collect_json_cursor_context(elem, cursor, path_segments, ranges);
                    break;
                }
            }
        }
        _ => {}
    }
    true
}

// MARK: - YAML

#[derive(Debug)]
struct YamlFrame {
    is_mapping: bool,
    start_line: usize,
    start_byte: usize,
    item_count: usize,
    expect_key: bool,
    current_key: Option<String>,
    seq_index: usize,
}

fn yaml_folds(source: &str, table: &OffsetTable<'_>) -> Vec<JavaFoldRegionResponse> {
    let mut regions = Vec::new();
    let mut stack: Vec<YamlFrame> = Vec::new();
    let mut parser = YamlParser::new_from_str(source);
    let mut parse_ok = true;

    for item in &mut parser {
        let Ok((event, span)) = item else {
            parse_ok = false;
            break;
        };
        let start_line = span.start.line().saturating_sub(1);
        let end_line = span.end.line().saturating_sub(1);
        match event {
            YamlEvent::MappingStart(_, _) => {
                bump_yaml_parent(&mut stack);
                stack.push(YamlFrame {
                    is_mapping: true,
                    start_line,
                    start_byte: span.start.index(),
                    item_count: 0,
                    expect_key: true,
                    current_key: None,
                    seq_index: 0,
                });
            }
            YamlEvent::MappingEnd => {
                if let Some(frame) = stack.pop() {
                    let count = frame.item_count;
                    let summary = if count == 1 {
                        "{ 1 key }".to_string()
                    } else {
                        format!("{{ {count} keys }}")
                    };
                    let fold_end = yaml_effective_end_line(table, frame.start_line, end_line);
                    if let Some(region) = table.make_inclusive_fold(
                        "object",
                        frame.start_line,
                        fold_end,
                        Some(summary),
                    ) {
                        regions.push(region);
                    }
                }
            }
            YamlEvent::SequenceStart(_, _) => {
                bump_yaml_parent(&mut stack);
                stack.push(YamlFrame {
                    is_mapping: false,
                    start_line,
                    start_byte: span.start.index(),
                    item_count: 0,
                    expect_key: false,
                    current_key: None,
                    seq_index: 0,
                });
            }
            YamlEvent::SequenceEnd => {
                if let Some(frame) = stack.pop() {
                    let count = frame.item_count;
                    let summary = if count == 1 {
                        "[ 1 item ]".to_string()
                    } else {
                        format!("[ {count} items ]")
                    };
                    let fold_end = yaml_effective_end_line(table, frame.start_line, end_line);
                    if let Some(region) = table.make_inclusive_fold(
                        "array",
                        frame.start_line,
                        fold_end,
                        Some(summary),
                    ) {
                        regions.push(region);
                    }
                }
            }
            YamlEvent::Scalar(_, style, _, _) => {
                bump_yaml_parent(&mut stack);
                if matches!(
                    style,
                    saphyr_parser::ScalarStyle::Literal | saphyr_parser::ScalarStyle::Folded
                ) && end_line > start_line
                {
                    let lines = end_line - start_line + 1;
                    if let Some(region) = table.make_inclusive_fold(
                        "block",
                        start_line,
                        end_line,
                        Some(format!("( {lines} lines )")),
                    ) {
                        regions.push(region);
                    }
                }
            }
            YamlEvent::Alias(_) => {
                bump_yaml_parent(&mut stack);
            }
            _ => {}
        }
    }

    if !parse_ok && regions.is_empty() {
        return scan_yaml_indentation_folds(table);
    }
    regions
}

fn bump_yaml_parent(stack: &mut [YamlFrame]) {
    if let Some(parent) = stack.last_mut() {
        if parent.is_mapping {
            if parent.expect_key {
                parent.item_count += 1;
                parent.expect_key = false;
            } else {
                parent.expect_key = true;
            }
        } else {
            parent.item_count += 1;
        }
    }
}

fn yaml_effective_end_line(
    table: &OffsetTable<'_>,
    start_line: usize,
    raw_end_line: usize,
) -> usize {
    let mut line = raw_end_line.min(table.line_count().saturating_sub(1));
    while line > start_line {
        let b_start = table.starts[line].0;
        let b_end = table.starts[line + 1].0;
        if !table.source[b_start..b_end].trim().is_empty() {
            break;
        }
        line -= 1;
    }
    line
}

fn scan_yaml_indentation_folds(table: &OffsetTable<'_>) -> Vec<JavaFoldRegionResponse> {
    let mut regions = Vec::new();
    let count = table.line_count();
    let mut stack: Vec<(usize, usize)> = Vec::new();
    for line in 0..count {
        let raw = &table.source[table.starts[line].0..table.starts[line + 1].0];
        let trimmed = raw.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let indent = raw.bytes().take_while(|b| *b == b' ').count();
        while let Some(&(top_indent, start_line)) = stack.last() {
            if indent <= top_indent {
                stack.pop();
                let end_line = yaml_effective_end_line(table, start_line, line.saturating_sub(1));
                if let Some(region) = table.make_inclusive_fold("block", start_line, end_line, None)
                {
                    regions.push(region);
                }
            } else {
                break;
            }
        }
        if trimmed.ends_with(':') || trimmed.ends_with('|') || trimmed.ends_with('>') {
            stack.push((indent, line));
        }
    }
    while let Some((_, start_line)) = stack.pop() {
        let end_line = yaml_effective_end_line(table, start_line, count.saturating_sub(1));
        if let Some(region) = table.make_inclusive_fold("block", start_line, end_line, None) {
            regions.push(region);
        }
    }
    regions
}

fn inspect_yaml(
    source: &str,
    table: &OffsetTable<'_>,
    cursor_byte: usize,
    include_outline: bool,
) -> StructuredInspectResponse {
    let mut diagnostics = Vec::new();
    let mut outline = Vec::new();
    let mut path_at_cursor = None;
    let mut best_ranges: Vec<(usize, usize)> = Vec::new();

    let mut stack: Vec<YamlFrame> = Vec::new();
    let mut parser = YamlParser::new_from_str(source);
    let mut active_ranges: Vec<(usize, usize)> = Vec::new();

    for item in &mut parser {
        match item {
            Ok((event, span)) => {
                let s_byte = span.start.index();
                let e_byte = span.end.index().max(s_byte);
                match event {
                    YamlEvent::MappingStart(_, _) => {
                        let key_seg = update_yaml_frame_on_value(&mut stack);
                        if include_outline {
                            if let Some(key) = key_seg {
                                if stack.len() <= 3 {
                                    let path = build_yaml_path(&stack, Some(key.as_str()));
                                    let (line, col) = table.byte_to_line_utf16(s_byte);
                                    outline.push(StructuredOutlineItem {
                                        name: key,
                                        detail: Some("mapping".to_string()),
                                        kind: "object".to_string(),
                                        path,
                                        line,
                                        utf16_column: col,
                                        end_line: line,
                                        children: Vec::new(),
                                    });
                                }
                            }
                        }
                        stack.push(YamlFrame {
                            is_mapping: true,
                            start_line: span.start.line().saturating_sub(1),
                            start_byte: s_byte,
                            item_count: 0,
                            expect_key: true,
                            current_key: None,
                            seq_index: 0,
                        });
                    }
                    YamlEvent::MappingEnd => {
                        if let Some(frame) = stack.pop() {
                            if cursor_byte >= frame.start_byte && cursor_byte <= e_byte {
                                active_ranges.push((frame.start_byte, e_byte));
                            }
                        }
                    }
                    YamlEvent::SequenceStart(_, _) => {
                        let key_seg = update_yaml_frame_on_value(&mut stack);
                        if include_outline {
                            if let Some(key) = key_seg {
                                if stack.len() <= 3 {
                                    let path = build_yaml_path(&stack, Some(key.as_str()));
                                    let (line, col) = table.byte_to_line_utf16(s_byte);
                                    outline.push(StructuredOutlineItem {
                                        name: key,
                                        detail: Some("sequence".to_string()),
                                        kind: "array".to_string(),
                                        path,
                                        line,
                                        utf16_column: col,
                                        end_line: line,
                                        children: Vec::new(),
                                    });
                                }
                            }
                        }
                        stack.push(YamlFrame {
                            is_mapping: false,
                            start_line: span.start.line().saturating_sub(1),
                            start_byte: s_byte,
                            item_count: 0,
                            expect_key: false,
                            current_key: None,
                            seq_index: 0,
                        });
                    }
                    YamlEvent::SequenceEnd => {
                        if let Some(frame) = stack.pop() {
                            if cursor_byte >= frame.start_byte && cursor_byte <= e_byte {
                                active_ranges.push((frame.start_byte, e_byte));
                            }
                        }
                    }
                    YamlEvent::Scalar(value, _, _, _) => {
                        let is_key = stack
                            .last()
                            .is_some_and(|frame| frame.is_mapping && frame.expect_key);
                        if is_key {
                            if let Some(parent) = stack.last_mut() {
                                parent.current_key = Some(value.to_string());
                                parent.expect_key = false;
                                parent.item_count += 1;
                            }
                            let path = build_yaml_path(&stack, None);
                            if include_outline && stack.len() == 1 {
                                let (line, col) = table.byte_to_line_utf16(s_byte);
                                outline.push(StructuredOutlineItem {
                                    name: value.to_string(),
                                    detail: None,
                                    kind: "property".to_string(),
                                    path: path.clone(),
                                    line,
                                    utf16_column: col,
                                    end_line: line,
                                    children: Vec::new(),
                                });
                            }
                            if cursor_byte >= s_byte && cursor_byte <= e_byte {
                                path_at_cursor = Some(path);
                                active_ranges.push((s_byte, e_byte));
                            }
                        } else {
                            let path = build_yaml_path(&stack, None);
                            if cursor_byte >= s_byte && cursor_byte <= e_byte {
                                path_at_cursor = Some(path);
                                active_ranges.push((s_byte, e_byte));
                            }
                            if let Some(parent) = stack.last_mut() {
                                if parent.is_mapping {
                                    parent.expect_key = true;
                                    parent.current_key = None;
                                } else {
                                    parent.seq_index += 1;
                                    parent.item_count += 1;
                                }
                            }
                        }
                    }
                    _ => {}
                }
            }
            Err(err) => {
                let marker = err.marker();
                let line = marker.line().saturating_sub(1);
                let col = marker.col();
                diagnostics.push(StructuredDiagnostic {
                    line,
                    utf16_column: col,
                    end_line: line,
                    end_utf16_column: col + 1,
                    severity: "error".to_string(),
                    message: err.info().to_string(),
                });
                break;
            }
        }
    }

    active_ranges.sort_by_key(|&(s, e)| e.saturating_sub(s));
    active_ranges.dedup();
    best_ranges.extend(active_ranges);
    let selection_stack = best_ranges
        .into_iter()
        .map(|(s, e)| table.range_from_bytes(s, e))
        .collect();

    StructuredInspectResponse {
        format: StructuredFormat::Yaml.as_str().to_string(),
        diagnostics,
        outline,
        path_at_cursor,
        selection_stack,
        matching_tag_range: None,
    }
}

fn update_yaml_frame_on_value(stack: &mut [YamlFrame]) -> Option<String> {
    let parent = stack.last_mut()?;
    if parent.is_mapping {
        parent.expect_key = true;
        parent.current_key.clone()
    } else {
        let idx = parent.seq_index;
        parent.seq_index += 1;
        parent.item_count += 1;
        Some(format!("[{idx}]"))
    }
}

fn build_yaml_path(stack: &[YamlFrame], extra: Option<&str>) -> String {
    let mut parts = Vec::new();
    for frame in stack {
        if frame.is_mapping {
            if let Some(ref key) = frame.current_key {
                parts.push(key.clone());
            }
        } else {
            parts.push(format!("[{}]", frame.seq_index));
        }
    }
    if let Some(seg) = extra {
        if parts.last().map(String::as_str) != Some(seg) {
            parts.push(seg.to_string());
        }
    }
    let mut out = String::new();
    for part in parts {
        if part.starts_with('[') {
            out.push_str(&part);
        } else {
            if !out.is_empty() {
                out.push('.');
            }
            out.push_str(&part);
        }
    }
    out
}

// MARK: - XML

fn xml_folds(source: &str, table: &OffsetTable<'_>) -> Vec<JavaFoldRegionResponse> {
    let options = XmlParsingOptions {
        allow_dtd: true,
        ..XmlParsingOptions::default()
    };
    let Ok(doc) = XmlDocument::parse_with_options(source, options) else {
        return Vec::new();
    };
    let mut regions = Vec::new();
    for node in doc.descendants() {
        let range = node.range();
        let (start_line, _) = table.byte_to_line_utf16(range.start);
        let (end_line, _) = table.byte_to_line_utf16(range.end.saturating_sub(1));
        if end_line <= start_line {
            continue;
        }
        if node.is_element() {
            let tag = node.tag_name().name();
            let line_span = end_line - start_line + 1;
            let summary = format!("<{tag} … {line_span} lines>");
            if let Some(region) =
                table.make_delimited_fold("element", start_line, end_line, Some(summary))
            {
                regions.push(region);
            }
        } else if node.is_comment() {
            if let Some(region) = table.make_inclusive_fold(
                "comment",
                start_line,
                end_line,
                Some("<!-- … -->".to_string()),
            ) {
                regions.push(region);
            }
        }
    }
    regions
}

fn inspect_xml(
    source: &str,
    table: &OffsetTable<'_>,
    cursor_byte: usize,
    include_outline: bool,
) -> StructuredInspectResponse {
    let options = XmlParsingOptions {
        allow_dtd: true,
        ..XmlParsingOptions::default()
    };
    let mut diagnostics = Vec::new();
    let mut outline = Vec::new();
    let mut path_at_cursor = None;
    let mut selection_stack = Vec::new();
    let mut matching_tag_range = None;

    match XmlDocument::parse_with_options(source, options) {
        Ok(doc) => {
            if include_outline {
                let root = doc.root_element();
                outline.push(xml_node_outline(root, "", table, 0));
            }
            let mut enclosing: Vec<XmlNode<'_, '_>> = Vec::new();
            for node in doc.descendants() {
                if !node.is_element() {
                    continue;
                }
                let r = node.range();
                if cursor_byte >= r.start && cursor_byte <= r.end {
                    enclosing.push(node);
                }
            }
            if let Some(&innermost) = enclosing.last() {
                path_at_cursor = Some(xml_xpath(innermost));
                matching_tag_range = xml_matching_tag_range(source, innermost, cursor_byte, table);
            }
            enclosing.reverse();
            selection_stack = enclosing
                .into_iter()
                .map(|n| table.range_from_bytes(n.range().start, n.range().end))
                .collect();
        }
        Err(err) => {
            let pos = err.pos();
            let line = pos.row.saturating_sub(1) as usize;
            let col = pos.col.saturating_sub(1) as usize;
            diagnostics.push(StructuredDiagnostic {
                line,
                utf16_column: col,
                end_line: line,
                end_utf16_column: col + 1,
                severity: "error".to_string(),
                message: err.to_string(),
            });
        }
    }

    StructuredInspectResponse {
        format: StructuredFormat::Xml.as_str().to_string(),
        diagnostics,
        outline,
        path_at_cursor,
        selection_stack,
        matching_tag_range,
    }
}

fn xml_node_outline(
    node: XmlNode<'_, '_>,
    parent_xpath: &str,
    table: &OffsetTable<'_>,
    depth: usize,
) -> StructuredOutlineItem {
    let tag = node.tag_name().name().to_string();
    let path = format!("{parent_xpath}/{tag}");
    let range = node.range();
    let (line, col) = table.byte_to_line_utf16(range.start);
    let (end_line, _) = table.byte_to_line_utf16(range.end.saturating_sub(1));
    let detail = node
        .attribute("id")
        .or_else(|| node.attribute("name"))
        .map(|val| truncate_preview(val, 32));
    let children = if depth < 12 {
        node.children()
            .filter(|child| child.is_element())
            .take(200)
            .map(|child| xml_node_outline(child, &path, table, depth + 1))
            .collect()
    } else {
        Vec::new()
    };
    StructuredOutlineItem {
        name: format!("<{tag}>"),
        detail,
        kind: "element".to_string(),
        path,
        line,
        utf16_column: col,
        end_line,
        children,
    }
}

fn xml_xpath(node: XmlNode<'_, '_>) -> String {
    let mut segments = Vec::new();
    let mut current = Some(node);
    while let Some(n) = current {
        if n.is_element() {
            let tag = n.tag_name().name();
            let mut same_count = 0usize;
            let mut position = 1usize;
            if let Some(parent) = n.parent() {
                for sibling in parent.children().filter(|c| c.is_element()) {
                    if sibling.tag_name().name() == tag {
                        same_count += 1;
                        if sibling.id() == n.id() {
                            position = same_count;
                        }
                    }
                }
            }
            if same_count > 1 {
                segments.push(format!("{tag}[{position}]"));
            } else {
                segments.push(tag.to_string());
            }
        }
        current = n.parent();
    }
    segments.reverse();
    format!("/{}", segments.join("/"))
}

fn xml_matching_tag_range(
    source: &str,
    node: XmlNode<'_, '_>,
    cursor_byte: usize,
    table: &OffsetTable<'_>,
) -> Option<StructuredUtf16Range> {
    let range = node.range();
    let slice = source.get(range.start..range.end)?;
    let open_end = slice.find('>')?;
    let open_tag = &slice[..=open_end];
    if open_tag.ends_with("/>") {
        return None;
    }
    let close_start_rel = slice.rfind("</")?;
    let open_abs = (range.start, range.start + open_end + 1);
    let close_abs = (range.start + close_start_rel, range.end);
    if cursor_byte >= open_abs.0 && cursor_byte <= open_abs.1 {
        Some(table.range_from_bytes(close_abs.0, close_abs.1))
    } else if cursor_byte >= close_abs.0 && cursor_byte <= close_abs.1 {
        Some(table.range_from_bytes(open_abs.0, open_abs.1))
    } else {
        None
    }
}

// MARK: - TOML

fn toml_folds(source: &str, table: &OffsetTable<'_>) -> Vec<JavaFoldRegionResponse> {
    let mut regions = Vec::new();
    collect_hash_comment_folds(table, &mut regions);
    if let Ok(doc) = TomlImDocument::parse(source) {
        collect_toml_table_folds(doc.as_table(), table, &mut regions);
        return regions;
    }
    regions.extend(scan_toml_fallback_folds(table));
    regions
}

/// Collects consecutive `#` comment lines while ignoring `#` characters that
/// appear inside TOML multiline basic (`"""..."""`) or literal (`'''...'''`)
/// strings.
fn collect_hash_comment_folds(table: &OffsetTable<'_>, regions: &mut Vec<JavaFoldRegionResponse>) {
    let mut comment_lines: Vec<usize> = Vec::new();
    let mut multiline_delim: Option<u8> = None;

    for line in 0..table.line_count() {
        let raw = &table.source[table.starts[line].0..table.starts[line + 1].0];
        let trimmed = raw.trim();
        if multiline_delim.is_none() && trimmed.starts_with('#') {
            comment_lines.push(line);
            continue;
        }
        // Advance TOML string lexer across `raw` to track multiline `"""` / `'''` boundaries.
        let bytes = raw.as_bytes();
        let mut i = 0usize;
        let mut single_quote: Option<u8> = None;
        while i < bytes.len() {
            if let Some(delim) = multiline_delim {
                if delim == b'"' && bytes[i] == b'\\' && i + 1 < bytes.len() {
                    i += 2;
                    continue;
                }
                if i + 2 < bytes.len()
                    && bytes[i] == delim
                    && bytes[i + 1] == delim
                    && bytes[i + 2] == delim
                {
                    multiline_delim = None;
                    i += 3;
                    continue;
                }
                i += 1;
                continue;
            }
            if let Some(q) = single_quote {
                if q == b'"' && bytes[i] == b'\\' && i + 1 < bytes.len() {
                    i += 2;
                    continue;
                }
                if bytes[i] == q {
                    single_quote = None;
                }
                i += 1;
                continue;
            }
            if bytes[i] == b'#' {
                break;
            }
            if i + 2 < bytes.len()
                && ((bytes[i] == b'"' && bytes[i + 1] == b'"' && bytes[i + 2] == b'"')
                    || (bytes[i] == b'\'' && bytes[i + 1] == b'\'' && bytes[i + 2] == b'\''))
            {
                multiline_delim = Some(bytes[i]);
                i += 3;
                continue;
            }
            if bytes[i] == b'"' || bytes[i] == b'\'' {
                single_quote = Some(bytes[i]);
            }
            i += 1;
        }
    }
    collect_consecutive_line_comment_folds(&mut comment_lines, table, "#", regions);
}

fn toml_table_full_span(table: &toml_edit::Table) -> Option<std::ops::Range<usize>> {
    let start = table.span()?.start;
    let mut end = table.span()?.end;
    for (_, item) in table.iter() {
        let item_end = match item {
            TomlItem::Table(sub) => toml_table_full_span(sub).map(|r| r.end),
            TomlItem::ArrayOfTables(arr) => arr
                .iter()
                .filter_map(|t| toml_table_full_span(t).map(|r| r.end))
                .max(),
            _ => item.span().map(|s| s.end),
        };
        if let Some(candidate) = item_end {
            end = end.max(candidate);
        }
    }
    Some(start..end)
}

fn collect_toml_table_folds(
    toml_table: &toml_edit::Table,
    offset_table: &OffsetTable<'_>,
    regions: &mut Vec<JavaFoldRegionResponse>,
) {
    for (key, item) in toml_table.iter() {
        match item {
            TomlItem::Table(sub) => {
                if let Some(span) = toml_table_full_span(sub) {
                    let (start_line, _) = offset_table.byte_to_line_utf16(span.start);
                    let (end_line, _) = offset_table.byte_to_line_utf16(span.end.saturating_sub(1));
                    let end_line = yaml_effective_end_line(offset_table, start_line, end_line);
                    let count = sub.len();
                    let summary = format!("[{key} … {count} keys]");
                    if let Some(region) = offset_table.make_inclusive_fold(
                        "object",
                        start_line,
                        end_line,
                        Some(summary),
                    ) {
                        regions.push(region);
                    }
                }
                collect_toml_table_folds(sub, offset_table, regions);
            }
            TomlItem::ArrayOfTables(arr) => {
                for sub in arr.iter() {
                    if let Some(span) = toml_table_full_span(sub) {
                        let (start_line, _) = offset_table.byte_to_line_utf16(span.start);
                        let (end_line, _) =
                            offset_table.byte_to_line_utf16(span.end.saturating_sub(1));
                        let end_line = yaml_effective_end_line(offset_table, start_line, end_line);
                        let summary = format!("[[{key}]] … {} keys", sub.len());
                        if let Some(region) = offset_table.make_inclusive_fold(
                            "array",
                            start_line,
                            end_line,
                            Some(summary),
                        ) {
                            regions.push(region);
                        }
                    }
                    collect_toml_table_folds(sub, offset_table, regions);
                }
            }
            TomlItem::Value(val) => {
                collect_toml_value_folds(val, offset_table, regions);
            }
            TomlItem::None => {}
        }
    }
}

fn collect_toml_value_folds(
    val: &toml_edit::Value,
    table: &OffsetTable<'_>,
    regions: &mut Vec<JavaFoldRegionResponse>,
) {
    match val {
        toml_edit::Value::Array(arr) => {
            if let Some(span) = arr.span() {
                let (start_line, _) = table.byte_to_line_utf16(span.start);
                let (end_line, _) = table.byte_to_line_utf16(span.end.saturating_sub(1));
                let summary = format!("[ {} items ]", arr.len());
                if let Some(region) =
                    table.make_delimited_fold("array", start_line, end_line, Some(summary))
                {
                    regions.push(region);
                }
            }
            for elem in arr.iter() {
                collect_toml_value_folds(elem, table, regions);
            }
        }
        toml_edit::Value::InlineTable(inline) => {
            if let Some(span) = inline.span() {
                let (start_line, _) = table.byte_to_line_utf16(span.start);
                let (end_line, _) = table.byte_to_line_utf16(span.end.saturating_sub(1));
                let summary = format!("{{ {} keys }}", inline.len());
                if let Some(region) =
                    table.make_delimited_fold("object", start_line, end_line, Some(summary))
                {
                    regions.push(region);
                }
            }
            for (_, child) in inline.iter() {
                collect_toml_value_folds(child, table, regions);
            }
        }
        toml_edit::Value::String(text) => {
            if let Some(span) = text.span() {
                let (start_line, _) = table.byte_to_line_utf16(span.start);
                let (end_line, _) = table.byte_to_line_utf16(span.end.saturating_sub(1));
                if end_line > start_line {
                    let count = end_line - start_line + 1;
                    if let Some(region) = table.make_delimited_fold(
                        "block",
                        start_line,
                        end_line,
                        Some(format!("\"…\" ({count} lines)")),
                    ) {
                        regions.push(region);
                    }
                }
            }
        }
        _ => {}
    }
}

fn scan_toml_fallback_folds(table: &OffsetTable<'_>) -> Vec<JavaFoldRegionResponse> {
    let mut regions = Vec::new();
    let count = table.line_count();
    let mut section_start: Option<(usize, String)> = None;
    let mut array_stack: Vec<usize> = Vec::new();
    for line in 0..count {
        let trimmed = table.source[table.starts[line].0..table.starts[line + 1].0].trim();
        if trimmed.starts_with('[') && trimmed.ends_with(']') && !trimmed.contains('=') {
            if let Some((start_line, header)) = section_start.take() {
                let end_line = yaml_effective_end_line(table, start_line, line.saturating_sub(1));
                if let Some(region) =
                    table.make_inclusive_fold("object", start_line, end_line, Some(header))
                {
                    regions.push(region);
                }
            }
            section_start = Some((line, trimmed.to_string()));
            continue;
        }
        if trimmed.starts_with('#') {
            continue;
        }
        if trimmed.ends_with('[') {
            array_stack.push(line);
        } else if (trimmed == "]" || trimmed == "],") && !array_stack.is_empty() {
            if let Some(open_line) = array_stack.pop() {
                if let Some(region) =
                    table.make_delimited_fold("array", open_line, line, Some("[ … ]".to_string()))
                {
                    regions.push(region);
                }
            }
        }
    }
    if let Some((start_line, header)) = section_start {
        let end_line = yaml_effective_end_line(table, start_line, count.saturating_sub(1));
        if let Some(region) =
            table.make_inclusive_fold("object", start_line, end_line, Some(header))
        {
            regions.push(region);
        }
    }
    regions
}

fn inspect_toml(
    source: &str,
    table: &OffsetTable<'_>,
    cursor_byte: usize,
    include_outline: bool,
) -> StructuredInspectResponse {
    let mut diagnostics = Vec::new();
    let mut outline = Vec::new();
    let mut path_at_cursor = None;
    let mut ranges: Vec<(usize, usize)> = Vec::new();

    match TomlImDocument::parse(source) {
        Ok(doc) => {
            if include_outline {
                outline = toml_table_outline(doc.as_table(), "", table);
            }
            collect_toml_cursor_context(
                doc.as_table(),
                "",
                cursor_byte,
                &mut path_at_cursor,
                &mut ranges,
            );
        }
        Err(err) => {
            let span = err.span().unwrap_or(0..0);
            let (line, col) = table.byte_to_line_utf16(span.start);
            let (end_line, end_col) = table.byte_to_line_utf16(span.end);
            diagnostics.push(StructuredDiagnostic {
                line,
                utf16_column: col,
                end_line,
                end_utf16_column: end_col.max(col + 1),
                severity: "error".to_string(),
                message: err.message().to_string(),
            });
        }
    }

    ranges.sort_by_key(|&(s, e)| e.saturating_sub(s));
    ranges.dedup();
    let selection_stack = ranges
        .into_iter()
        .map(|(s, e)| table.range_from_bytes(s, e))
        .collect();

    StructuredInspectResponse {
        format: StructuredFormat::Toml.as_str().to_string(),
        diagnostics,
        outline,
        path_at_cursor,
        selection_stack,
        matching_tag_range: None,
    }
}

fn toml_table_outline(
    toml_table: &toml_edit::Table,
    prefix: &str,
    offset_table: &OffsetTable<'_>,
) -> Vec<StructuredOutlineItem> {
    let mut items = Vec::new();
    for (key, item) in toml_table.iter() {
        let path = if prefix.is_empty() {
            key.to_string()
        } else {
            format!("{prefix}.{key}")
        };
        let span = item.span().unwrap_or(0..0);
        let (line, col) = offset_table.byte_to_line_utf16(span.start);
        let (end_line, _) = offset_table.byte_to_line_utf16(span.end.saturating_sub(1));
        match item {
            TomlItem::Table(sub) => {
                let full = toml_table_full_span(sub).unwrap_or(0..0);
                let (t_line, t_col) = offset_table.byte_to_line_utf16(full.start);
                let (t_end, _) = offset_table.byte_to_line_utf16(full.end.saturating_sub(1));
                items.push(StructuredOutlineItem {
                    name: key.to_string(),
                    detail: Some(format!("[{path}]")),
                    kind: "object".to_string(),
                    path: path.clone(),
                    line: t_line,
                    utf16_column: t_col,
                    end_line: t_end,
                    children: toml_table_outline(sub, &path, offset_table),
                });
            }
            TomlItem::ArrayOfTables(arr) => {
                for (idx, sub) in arr.iter().enumerate() {
                    let elem_path = format!("{path}[{idx}]");
                    let elem_span = toml_table_full_span(sub).unwrap_or(0..0);
                    let (e_line, e_col) = offset_table.byte_to_line_utf16(elem_span.start);
                    let (e_end, _) =
                        offset_table.byte_to_line_utf16(elem_span.end.saturating_sub(1));
                    items.push(StructuredOutlineItem {
                        name: format!("{key}[{idx}]"),
                        detail: Some(format!("[[{path}]]")),
                        kind: "array".to_string(),
                        path: elem_path.clone(),
                        line: e_line,
                        utf16_column: e_col,
                        end_line: e_end,
                        children: toml_table_outline(sub, &elem_path, offset_table),
                    });
                }
            }
            TomlItem::Value(val) => {
                items.push(StructuredOutlineItem {
                    name: key.to_string(),
                    detail: Some(truncate_preview(val.to_string().trim(), 40)),
                    kind: "property".to_string(),
                    path,
                    line,
                    utf16_column: col,
                    end_line,
                    children: Vec::new(),
                });
            }
            TomlItem::None => {}
        }
    }
    items
}

fn collect_toml_cursor_context(
    toml_table: &toml_edit::Table,
    prefix: &str,
    cursor: usize,
    best_path: &mut Option<String>,
    ranges: &mut Vec<(usize, usize)>,
) {
    if let Some(span) = toml_table.span() {
        if cursor >= span.start && cursor <= span.end {
            ranges.push((span.start, span.end));
        }
    }
    for (key, item) in toml_table.iter() {
        let path = if prefix.is_empty() {
            key.to_string()
        } else {
            format!("{prefix}.{key}")
        };
        if let Some(span) = item.span() {
            if cursor >= span.start && cursor <= span.end {
                *best_path = Some(path.clone());
                ranges.push((span.start, span.end));
            }
        }
        match item {
            TomlItem::Table(sub) => {
                collect_toml_cursor_context(sub, &path, cursor, best_path, ranges);
            }
            TomlItem::ArrayOfTables(arr) => {
                for (idx, sub) in arr.iter().enumerate() {
                    let elem_path = format!("{path}[{idx}]");
                    if let Some(span) = sub.span() {
                        if cursor >= span.start && cursor <= span.end {
                            *best_path = Some(elem_path.clone());
                            ranges.push((span.start, span.end));
                        }
                    }
                    collect_toml_cursor_context(sub, &elem_path, cursor, best_path, ranges);
                }
            }
            _ => {}
        }
    }
}

// MARK: - Formatting, Minification, Sorting, and Conversion

fn jsonc_to_serde(value: jsonc_parser::JsonValue<'_>) -> SerdeJsonValue {
    match value {
        jsonc_parser::JsonValue::String(s) => SerdeJsonValue::String(s.into_owned()),
        jsonc_parser::JsonValue::Number(n) => {
            serde_json::from_str::<SerdeJsonValue>(n).unwrap_or(SerdeJsonValue::Null)
        }
        jsonc_parser::JsonValue::Boolean(b) => SerdeJsonValue::Bool(b),
        jsonc_parser::JsonValue::Null => SerdeJsonValue::Null,
        jsonc_parser::JsonValue::Array(items) => {
            SerdeJsonValue::Array(items.into_iter().map(jsonc_to_serde).collect())
        }
        jsonc_parser::JsonValue::Object(obj) => {
            let mut map = JsonMap::with_capacity(obj.len());
            for (k, v) in obj {
                map.insert(k.into_owned(), jsonc_to_serde(v));
            }
            SerdeJsonValue::Object(map)
        }
    }
}

fn parse_to_serde_value(
    format: StructuredFormat,
    source: &str,
) -> Result<SerdeJsonValue, CoreError> {
    match format {
        StructuredFormat::Json => jsonc_parser::parse_to_value(source, &json_parse_options())
            .map_err(|err| CoreError::new(ErrorCode::ParseFailed, format!("Invalid JSON: {err}")))?
            .map(jsonc_to_serde)
            .ok_or_else(|| CoreError::new(ErrorCode::ParseFailed, "JSON document is empty")),
        StructuredFormat::Jsonl => Ok(SerdeJsonValue::Array(parse_jsonl_records(source)?)),
        StructuredFormat::Yaml => serde_yaml_ng::from_str::<SerdeJsonValue>(source)
            .map_err(|err| CoreError::new(ErrorCode::ParseFailed, format!("Invalid YAML: {err}"))),
        StructuredFormat::Toml => {
            let value: toml::Value = toml::from_str(source).map_err(|err| {
                CoreError::new(ErrorCode::ParseFailed, format!("Invalid TOML: {err}"))
            })?;
            serde_json::to_value(value).map_err(|err| {
                CoreError::new(
                    ErrorCode::ParseFailed,
                    format!("TOML conversion failed: {err}"),
                )
            })
        }
        StructuredFormat::Xml => Err(CoreError::new(
            ErrorCode::InvalidRequest,
            "Direct XML value conversion to JSON/YAML/TOML is not supported; use XML format/minify",
        )),
    }
}

fn format_json_value(value: &SerdeJsonValue, indent_width: usize) -> Result<String, CoreError> {
    let indent_bytes = " ".repeat(indent_width);
    let formatter = serde_json::ser::PrettyFormatter::with_indent(indent_bytes.as_bytes());
    let mut buf = Vec::new();
    let mut serializer = serde_json::Serializer::with_formatter(&mut buf, formatter);
    serde::Serialize::serialize(value, &mut serializer).map_err(|err| {
        CoreError::new(ErrorCode::ParseFailed, format!("JSON format failed: {err}"))
    })?;
    let mut out = String::from_utf8(buf).unwrap_or_default();
    out.push('\n');
    Ok(out)
}

fn format_structured(
    format: StructuredFormat,
    source: &str,
    indent_width: usize,
) -> Result<String, CoreError> {
    match format {
        StructuredFormat::Json => {
            let value = parse_to_serde_value(StructuredFormat::Json, source)?;
            format_json_value(&value, indent_width)
        }
        StructuredFormat::Jsonl => {
            let records = parse_jsonl_records(source)?;
            format_jsonl_records(&records)
        }
        StructuredFormat::Yaml => {
            let value = parse_to_serde_value(StructuredFormat::Yaml, source)?;
            serde_yaml_ng::to_string(&value).map_err(|err| {
                CoreError::new(ErrorCode::ParseFailed, format!("YAML format failed: {err}"))
            })
        }
        StructuredFormat::Toml => {
            // Preserve user comments and table structure using toml_edit!
            let mut doc = source.parse::<TomlDocument>().map_err(|err| {
                CoreError::new(ErrorCode::ParseFailed, format!("Invalid TOML: {err}"))
            })?;
            doc.fmt();
            Ok(doc.to_string())
        }
        StructuredFormat::Xml => format_xml(source, indent_width),
    }
}

fn minify_structured(format: StructuredFormat, source: &str) -> Result<String, CoreError> {
    match format {
        StructuredFormat::Json => {
            let value = parse_to_serde_value(StructuredFormat::Json, source)?;
            serde_json::to_string(&value).map_err(|err| {
                CoreError::new(ErrorCode::ParseFailed, format!("JSON minify failed: {err}"))
            })
        }
        StructuredFormat::Jsonl => {
            let records = parse_jsonl_records(source)?;
            format_jsonl_records(&records)
        }
        StructuredFormat::Xml => minify_xml(source),
        StructuredFormat::Yaml | StructuredFormat::Toml => Err(CoreError::new(
            ErrorCode::InvalidRequest,
            "Minify is only applicable to JSON and XML documents",
        )),
    }
}

fn sort_keys_structured(
    format: StructuredFormat,
    source: &str,
    indent_width: usize,
) -> Result<String, CoreError> {
    match format {
        StructuredFormat::Toml => {
            let mut doc = source.parse::<TomlDocument>().map_err(|err| {
                CoreError::new(ErrorCode::ParseFailed, format!("Invalid TOML: {err}"))
            })?;
            doc.as_table_mut().sort_values();
            Ok(doc.to_string())
        }
        StructuredFormat::Jsonl => {
            let records: Vec<SerdeJsonValue> = parse_jsonl_records(source)?
                .into_iter()
                .map(sort_json_value_keys)
                .collect();
            format_jsonl_records(&records)
        }
        StructuredFormat::Json | StructuredFormat::Yaml => {
            let value = sort_json_value_keys(parse_to_serde_value(format, source)?);
            if format == StructuredFormat::Json {
                format_json_value(&value, indent_width)
            } else {
                serde_yaml_ng::to_string(&value).map_err(|err| {
                    CoreError::new(ErrorCode::ParseFailed, format!("YAML export failed: {err}"))
                })
            }
        }
        StructuredFormat::Xml => Err(CoreError::new(
            ErrorCode::InvalidRequest,
            "Sort keys is supported for JSON, YAML, and TOML documents",
        )),
    }
}

fn sort_json_value_keys(value: SerdeJsonValue) -> SerdeJsonValue {
    match value {
        SerdeJsonValue::Object(map) => {
            let sorted: BTreeMap<String, SerdeJsonValue> = map
                .into_iter()
                .map(|(k, v)| (k, sort_json_value_keys(v)))
                .collect();
            let mut out = JsonMap::with_capacity(sorted.len());
            for (k, v) in sorted {
                out.insert(k, v);
            }
            SerdeJsonValue::Object(out)
        }
        SerdeJsonValue::Array(items) => {
            SerdeJsonValue::Array(items.into_iter().map(sort_json_value_keys).collect())
        }
        other => other,
    }
}

fn format_xml(source: &str, indent_width: usize) -> Result<String, CoreError> {
    let options = XmlParsingOptions {
        allow_dtd: true,
        ..XmlParsingOptions::default()
    };
    let doc = XmlDocument::parse_with_options(source, options)
        .map_err(|err| CoreError::new(ErrorCode::ParseFailed, format!("Invalid XML: {err}")))?;
    let mut out = String::with_capacity(source.len() + 64);
    let trimmed = source.trim_start();
    if trimmed.starts_with("<?xml") {
        if let Some(end) = trimmed.find("?>") {
            out.push_str(&trimmed[..end + 2]);
            out.push('\n');
        }
    }
    for child in doc.root().children() {
        write_xml_node(child, 0, indent_width, &mut out);
    }
    Ok(out)
}

fn write_xml_node(node: XmlNode<'_, '_>, depth: usize, indent_width: usize, out: &mut String) {
    let indent = " ".repeat(depth * indent_width);
    if node.is_comment() {
        out.push_str(&indent);
        out.push_str("<!--");
        out.push_str(node.text().unwrap_or_default());
        out.push_str("-->\n");
        return;
    }
    if node.is_pi() {
        if let Some(pi) = node.pi() {
            out.push_str(&indent);
            out.push_str("<?");
            out.push_str(pi.target);
            if let Some(val) = pi.value {
                out.push(' ');
                out.push_str(val);
            }
            out.push_str("?>\n");
        }
        return;
    }
    if !node.is_element() {
        return;
    }
    let tag = format_xml_tag_name(node);
    out.push_str(&indent);
    out.push('<');
    out.push_str(&tag);
    for attr in node.attributes() {
        out.push(' ');
        out.push_str(attr.name());
        out.push_str("=\"");
        out.push_str(&escape_xml_attr(attr.value()));
        out.push('"');
    }
    let meaningful_children: Vec<XmlNode<'_, '_>> = node
        .children()
        .filter(|child| {
            child.is_element()
                || child.is_comment()
                || child.is_pi()
                || (child.is_text() && !child.text().unwrap_or_default().trim().is_empty())
        })
        .collect();
    if meaningful_children.is_empty() {
        out.push_str("/>\n");
        return;
    }
    if meaningful_children.len() == 1 && meaningful_children[0].is_text() {
        out.push('>');
        out.push_str(&escape_xml_text(
            meaningful_children[0].text().unwrap_or_default().trim(),
        ));
        out.push_str("</");
        out.push_str(&tag);
        out.push_str(">\n");
        return;
    }
    out.push_str(">\n");
    for child in meaningful_children {
        if child.is_text() {
            let text = child.text().unwrap_or_default().trim();
            if !text.is_empty() {
                out.push_str(&" ".repeat((depth + 1) * indent_width));
                out.push_str(&escape_xml_text(text));
                out.push('\n');
            }
        } else {
            write_xml_node(child, depth + 1, indent_width, out);
        }
    }
    out.push_str(&indent);
    out.push_str("</");
    out.push_str(&tag);
    out.push_str(">\n");
}

fn minify_xml(source: &str) -> Result<String, CoreError> {
    let options = XmlParsingOptions {
        allow_dtd: true,
        ..XmlParsingOptions::default()
    };
    let doc = XmlDocument::parse_with_options(source, options)
        .map_err(|err| CoreError::new(ErrorCode::ParseFailed, format!("Invalid XML: {err}")))?;
    let mut out = String::with_capacity(source.len());
    let trimmed = source.trim_start();
    if trimmed.starts_with("<?xml") {
        if let Some(end) = trimmed.find("?>") {
            out.push_str(&trimmed[..end + 2]);
        }
    }
    for child in doc.root().children() {
        write_xml_node_minified(child, &mut out);
    }
    Ok(out)
}

fn write_xml_node_minified(node: XmlNode<'_, '_>, out: &mut String) {
    if !node.is_element() {
        return;
    }
    let tag = format_xml_tag_name(node);
    out.push('<');
    out.push_str(&tag);
    for attr in node.attributes() {
        out.push(' ');
        out.push_str(attr.name());
        out.push_str("=\"");
        out.push_str(&escape_xml_attr(attr.value()));
        out.push('"');
    }
    let children: Vec<XmlNode<'_, '_>> = node
        .children()
        .filter(|child| {
            child.is_element()
                || (child.is_text() && !child.text().unwrap_or_default().trim().is_empty())
        })
        .collect();
    if children.is_empty() {
        out.push_str("/>");
        return;
    }
    out.push('>');
    for child in children {
        if child.is_text() {
            out.push_str(&escape_xml_text(child.text().unwrap_or_default().trim()));
        } else {
            write_xml_node_minified(child, out);
        }
    }
    out.push_str("</");
    out.push_str(&tag);
    out.push('>');
}

fn format_xml_tag_name(node: XmlNode<'_, '_>) -> String {
    let name = node.tag_name().name();
    if let Some(ns) = node.tag_name().namespace() {
        if let Some(prefix) = node.lookup_prefix(ns) {
            return format!("{prefix}:{name}");
        }
    }
    name.to_string()
}

fn escape_xml_text(value: &str) -> String {
    value
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn escape_xml_attr(value: &str) -> String {
    escape_xml_text(value).replace('"', "&quot;")
}

fn truncate_preview(text: &str, max_chars: usize) -> String {
    let mut chars = text.chars();
    let collected: String = chars.by_ref().take(max_chars).collect();
    if chars.next().is_some() {
        format!("{collected}…")
    } else {
        collected
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn jsonc_folding_includes_arrays_objects_and_summaries() {
        let source = "{\n  // comment\n  \"server\": {\n    \"host\": \"127.0.0.1\",\n    \"ports\": [\n      8080,\n      8443\n    ]\n  }\n}\n";
        let regions = fold_regions("config.jsonc", source).unwrap();
        assert!(regions.iter().any(|r| r.kind == "object"
            && r.start_line == 0
            && r.summary.as_deref() == Some("{ 1 key }")));
        assert!(regions.iter().any(|r| r.kind == "object"
            && r.start_line == 2
            && r.summary.as_deref() == Some("{ 2 keys }")));
        assert!(regions.iter().any(|r| r.kind == "array"
            && r.start_line == 4
            && r.summary.as_deref() == Some("[ 2 items ]")));
    }

    #[test]
    fn json_inspect_returns_jsonpath_outline_and_selection_stack() {
        let source =
            "{\n  \"server\": {\n    \"routes\": [\n      { \"timeout\": 30 }\n    ]\n  }\n}\n";
        let result = inspect(StructuredInspectRequest {
            path: "app.json".to_string(),
            source: source.to_string(),
            line: 3,
            utf16_column: 18,
            include_outline: true,
        });
        assert!(result.diagnostics.is_empty());
        assert_eq!(
            result.path_at_cursor.as_deref(),
            Some("$.server.routes[0].timeout")
        );
        assert!(result.selection_stack.len() >= 4);
        assert_eq!(result.outline[0].name, "server");
    }

    #[test]
    fn yaml_xml_and_toml_folds_and_transforms_work_offline() {
        let yaml = "server:\n  host: localhost\n  ports:\n    - 80\n    - 443\n";
        let yaml_folds = fold_regions("deploy.yaml", yaml).unwrap();
        assert!(yaml_folds.len() >= 2);
        let to_json = transform(StructuredTransformRequest {
            path: "deploy.yaml".to_string(),
            source: yaml.to_string(),
            action: "toJson".to_string(),
            indent_width: Some(2),
        })
        .unwrap();
        assert!(to_json.text.contains("\"host\": \"localhost\""));

        let xml =
            "<project>\n  <dependencies>\n    <dep id=\"a\"/>\n  </dependencies>\n</project>\n";
        let xml_folds = fold_regions("pom.xml", xml).unwrap();
        assert!(xml_folds
            .iter()
            .any(|r| r.kind == "element" && r.start_line == 0));
        let xml_inspect = inspect(StructuredInspectRequest {
            path: "pom.xml".to_string(),
            source: xml.to_string(),
            line: 1,
            utf16_column: 5,
            include_outline: true,
        });
        assert_eq!(
            xml_inspect.path_at_cursor.as_deref(),
            Some("/project/dependencies")
        );
        assert!(xml_inspect.matching_tag_range.is_some());

        let toml = "[package]\nname = \"demo\"\nfeatures = [\n  \"a\",\n  \"b\"\n]\n";
        let toml_folds = fold_regions("Cargo.toml", toml).unwrap();
        assert!(toml_folds.iter().any(|r| r.kind == "object"));
        assert!(toml_folds.iter().any(|r| r.kind == "array"));
    }

    #[test]
    fn jsonl_inspect_and_transforms_handle_line_delimited_records() {
        let jsonl = "{\"b\": 2, \"a\": 1}\n{\"user\": {\"id\": 7}}\n";
        let inspected = inspect(StructuredInspectRequest {
            path: "events.jsonl".to_string(),
            source: jsonl.to_string(),
            line: 1,
            utf16_column: 17,
            include_outline: true,
        });
        assert_eq!(inspected.format, "jsonl");
        assert!(inspected.diagnostics.is_empty());
        assert_eq!(inspected.outline.len(), 2);
        assert_eq!(inspected.path_at_cursor.as_deref(), Some("$[1].user.id"));

        let sorted = transform(StructuredTransformRequest {
            path: "events.jsonl".to_string(),
            source: jsonl.to_string(),
            action: "sortKeys".to_string(),
            indent_width: Some(2),
        })
        .unwrap();
        assert_eq!(sorted.text, "{\"a\":1,\"b\":2}\n{\"user\":{\"id\":7}}\n");

        let as_json = transform(StructuredTransformRequest {
            path: "events.jsonl".to_string(),
            source: jsonl.to_string(),
            action: "toJson".to_string(),
            indent_width: Some(2),
        })
        .unwrap();
        assert_eq!(as_json.target_extension.as_deref(), Some("json"));
        assert!(as_json.text.trim_start().starts_with('['));
    }

    #[test]
    fn offset_table_byte_to_line_matches_utf16_lookup_across_multibyte_lines() {
        let source = "{\n  \"emoji\": \"🚀🎉\",\n  \"cjk\": \"中文\",\n  \"tail\": 1\n}\n";
        let table = OffsetTable::new(source);
        for (byte_offset, _) in source.char_indices() {
            assert_eq!(
                table.byte_to_line(byte_offset),
                table.byte_to_line_utf16(byte_offset).0
            );
        }
        assert_eq!(
            table.byte_to_line(source.len()),
            table.byte_to_line_utf16(source.len()).0
        );
        assert_eq!(OffsetTable::new("").byte_to_line(0), 0);
    }

    #[test]
    fn json_outline_enforces_max_depth_and_global_node_cap() {
        // Verify recursion depth is bounded even for nested objects deeper than 16 levels.
        let mut deep = String::new();
        for level in 0..24 {
            deep.push_str(&format!("{{\"l{level}\":"));
        }
        deep.push_str("1");
        for _ in 0..24 {
            deep.push('}');
        }
        let deep_result = inspect(StructuredInspectRequest {
            path: "deep.json".to_string(),
            source: deep,
            line: 0,
            utf16_column: 0,
            include_outline: true,
        });
        fn max_depth(items: &[StructuredOutlineItem]) -> usize {
            items
                .iter()
                .map(|item| 1 + max_depth(&item.children))
                .max()
                .unwrap_or(0)
        }
        fn total_nodes(items: &[StructuredOutlineItem]) -> usize {
            items
                .iter()
                .map(|item| 1 + total_nodes(&item.children))
                .sum()
        }
        assert_eq!(max_depth(&deep_result.outline), JSON_OUTLINE_MAX_DEPTH);

        // Verify wide multi-level Swagger-like JSON stays within the global 2,000-node budget.
        let mut wide = String::from("{\n");
        for i in 0..100 {
            if i > 0 {
                wide.push_str(",\n");
            }
            wide.push_str(&format!("  \"ep_{i}\": {{"));
            for j in 0..40 {
                if j > 0 {
                    wide.push(',');
                }
                wide.push_str(&format!("\"f_{j}\": {j}"));
            }
            wide.push('}');
        }
        wide.push_str("\n}\n");
        let wide_result = inspect(StructuredInspectRequest {
            path: "swagger.json".to_string(),
            source: wide,
            line: 0,
            utf16_column: 0,
            include_outline: true,
        });
        assert!(wide_result.diagnostics.is_empty());
        assert_eq!(total_nodes(&wide_result.outline), JSON_OUTLINE_MAX_NODES);
    }

    #[test]
    fn structured_inspect_include_outline_defaults_true_and_omits_outline_when_false() {
        let json_payload = serde_json::json!({
            "path": "api.json",
            "source": "{\n  \"server\": { \"port\": 8080 }\n}\n",
            "line": 1,
            "utf16Column": 18
        });
        let decoded: StructuredInspectRequest = serde_json::from_value(json_payload).unwrap();
        assert!(decoded.include_outline);

        let with_outline = inspect(decoded.clone());
        assert!(!with_outline.outline.is_empty());
        assert_eq!(
            with_outline.path_at_cursor.as_deref(),
            Some("$.server.port")
        );

        let without_outline = inspect(StructuredInspectRequest {
            include_outline: false,
            ..decoded
        });
        assert!(without_outline.outline.is_empty());
        assert!(without_outline.diagnostics.is_empty());
        assert_eq!(
            without_outline.path_at_cursor.as_deref(),
            Some("$.server.port")
        );
        assert!(!without_outline.selection_stack.is_empty());

        let invalid_without_outline = inspect(StructuredInspectRequest {
            path: "broken.json".to_string(),
            source: "{ \"a\": }".to_string(),
            line: 0,
            utf16_column: 0,
            include_outline: false,
        });
        assert!(invalid_without_outline.outline.is_empty());
        assert_eq!(invalid_without_outline.diagnostics.len(), 1);
    }
}
