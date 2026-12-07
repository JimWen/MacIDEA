//! Deterministic single-pass multi-language fold region scanner for the native editor.
//!
//! Produces the exact `JavaFoldRegionResponse` wire shape (zero-based lines and
//! UTF-16 hidden spans) so macOS folding controls work identically across Go,
//! Rust, Python, Java, Swift, TypeScript, and C-family buffers without starting
//! an LSP server.

use crate::protocol::JavaFoldRegionResponse;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// Request payload for `editor.foldRegions`.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EditorFoldRegionsRequest {
    /// File path or name whose extension selects the language fold scanner.
    pub path: String,
    /// Complete UTF-8 text of the editor buffer.
    pub source: String,
}

/// Response payload returned by `editor.foldRegions`.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EditorFoldRegionsResponse {
    /// Deterministically sorted non-duplicate fold regions.
    pub fold_regions: Vec<JavaFoldRegionResponse>,
}

/// Precomputed line byte and UTF-16 offset table for O(1) line/offset queries.
struct LineTable<'a> {
    source: &'a str,
    /// One entry `(byte_start, utf16_start)` per line plus one EOF sentinel.
    starts: Vec<(usize, usize)>,
}

impl<'a> LineTable<'a> {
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

    fn line_str(&self, line: usize) -> &'a str {
        let start = self.starts[line].0;
        let end = self.starts[line + 1].0;
        self.source[start..end].trim_end_matches(['\r', '\n'])
    }

    fn line_start_utf16(&self, line: usize) -> usize {
        self.starts[line].1
    }

    fn line_end_utf16(&self, line: usize) -> usize {
        self.starts[line + 1].1
    }

    fn line_for_byte(&self, byte_offset: usize) -> usize {
        let count = self.line_count();
        if count == 0 {
            return 0;
        }
        match self.starts[..count].binary_search_by_key(&byte_offset, |&(b, _)| b) {
            Ok(index) => index,
            Err(index) => index.saturating_sub(1),
        }
    }

    fn make_brace_region(
        &self,
        kind: &str,
        start_line: usize,
        end_line: usize,
    ) -> Option<JavaFoldRegionResponse> {
        self.make_brace_region_with_summary(kind, start_line, end_line, None)
    }

    fn make_brace_region_with_summary(
        &self,
        kind: &str,
        start_line: usize,
        end_line: usize,
        summary: Option<String>,
    ) -> Option<JavaFoldRegionResponse> {
        if end_line <= start_line || end_line >= self.line_count() {
            return None;
        }
        let hidden_start = self.line_end_utf16(start_line);
        let hidden_end = self.line_start_utf16(end_line);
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

    fn make_inclusive_region(
        &self,
        kind: &str,
        start_line: usize,
        end_line: usize,
    ) -> Option<JavaFoldRegionResponse> {
        self.make_inclusive_region_with_summary(kind, start_line, end_line, None)
    }

    fn make_inclusive_region_with_summary(
        &self,
        kind: &str,
        start_line: usize,
        end_line: usize,
        summary: Option<String>,
    ) -> Option<JavaFoldRegionResponse> {
        if end_line <= start_line || end_line >= self.line_count() {
            return None;
        }
        let hidden_start = self.line_end_utf16(start_line);
        let hidden_end = self.line_end_utf16(end_line);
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
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum FoldLanguage {
    Go,
    Rust,
    Python,
    Sql,
    ConfigSections,
    Markup,
    GenericBrace,
}

/// Computes deterministic multi-language fold regions for `request`.
pub(crate) fn fold_regions(request: EditorFoldRegionsRequest) -> EditorFoldRegionsResponse {
    if request.source.is_empty() {
        return EditorFoldRegionsResponse {
            fold_regions: Vec::new(),
        };
    }
    if let Some(structured) = super::structured_data::fold_regions(&request.path, &request.source) {
        return EditorFoldRegionsResponse {
            fold_regions: finalize_regions(structured),
        };
    }
    let Some(language) = fold_language_for_path(&request.path) else {
        return EditorFoldRegionsResponse {
            fold_regions: Vec::new(),
        };
    };
    let table = LineTable::new(&request.source);
    let regions = match language {
        FoldLanguage::Python => scan_python_folds(&table),
        FoldLanguage::Go => scan_brace_language_folds(&table, FoldLanguage::Go),
        FoldLanguage::Rust => scan_brace_language_folds(&table, FoldLanguage::Rust),
        FoldLanguage::Sql => scan_sql_folds(&table),
        FoldLanguage::ConfigSections => scan_config_section_folds(&table),
        FoldLanguage::Markup => scan_markup_folds(&table),
        FoldLanguage::GenericBrace => scan_brace_language_folds(&table, FoldLanguage::GenericBrace),
    };
    EditorFoldRegionsResponse {
        fold_regions: finalize_regions(regions),
    }
}

fn fold_language_for_path(path: &str) -> Option<FoldLanguage> {
    let file_name = path
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or(path)
        .to_ascii_lowercase();
    if matches!(
        file_name.as_str(),
        ".editorconfig" | ".gitconfig" | ".env" | ".env.local" | ".env.example"
    ) || file_name.starts_with(".env.")
    {
        return Some(FoldLanguage::ConfigSections);
    }
    let ext = file_name.rsplit('.').next()?;
    match ext {
        "go" => Some(FoldLanguage::Go),
        "rs" => Some(FoldLanguage::Rust),
        "py" | "pyi" | "pyw" => Some(FoldLanguage::Python),
        "sql" | "psql" | "mysql" | "sqlite" | "ddl" | "dml" | "plsql" => Some(FoldLanguage::Sql),
        "ini" | "conf" | "cfg" | "cnf" | "properties" => Some(FoldLanguage::ConfigSections),
        "html" | "htm" | "xhtml" | "gohtml" | "tmpl" | "vue" | "svelte" => {
            Some(FoldLanguage::Markup)
        }
        "java" | "kt" | "kts" | "swift" | "js" | "jsx" | "mjs" | "cjs" | "ts" | "tsx" | "mts"
        | "cts" | "c" | "h" | "cc" | "cpp" | "cxx" | "hpp" | "hh" | "m" | "mm" | "cs" | "php"
        | "css" | "scss" | "less" | "json" | "jsonc" | "zig" | "dart" | "scala" => {
            Some(FoldLanguage::GenericBrace)
        }
        _ => None,
    }
}

fn scan_brace_language_folds(
    table: &LineTable<'_>,
    language: FoldLanguage,
) -> Vec<JavaFoldRegionResponse> {
    let mut regions = Vec::new();
    let nested_block_comments = matches!(language, FoldLanguage::Rust | FoldLanguage::GenericBrace);
    let source = table.source;
    let bytes = source.as_bytes();
    let mut index = 0usize;
    let mut brace_stack: Vec<(usize, String)> = Vec::new();
    let mut import_paren_start: Option<usize> = None;

    while index < bytes.len() {
        let byte = bytes[index];
        let next = bytes.get(index + 1).copied().unwrap_or(0);

        // Single-line comment: skip to newline.
        if byte == b'/' && next == b'/' {
            index += 2;
            while index < bytes.len() && bytes[index] != b'\n' {
                index += 1;
            }
            continue;
        }

        // Block comment (supports Rust nested `/* /* */ */`).
        if byte == b'/' && next == b'*' {
            let start_byte = index;
            let mut depth = 1usize;
            index += 2;
            while index < bytes.len() && depth > 0 {
                let c = bytes[index];
                let n = bytes.get(index + 1).copied().unwrap_or(0);
                if nested_block_comments && c == b'/' && n == b'*' {
                    depth += 1;
                    index += 2;
                } else if c == b'*' && n == b'/' {
                    depth -= 1;
                    index += 2;
                } else {
                    index += 1;
                }
            }
            let start_line = table.line_for_byte(start_byte);
            let end_line = table.line_for_byte(index.saturating_sub(1));
            if let Some(region) = table.make_inclusive_region("comment", start_line, end_line) {
                regions.push(region);
            }
            continue;
        }

        // Rust raw strings: `r"..."`, `r#"..."#`, `br#"..."#`, `cr#"..."#`.
        if language == FoldLanguage::Rust {
            if let Some(end_idx) = try_skip_rust_raw_string(bytes, index) {
                index = end_idx;
                continue;
            }
        }

        // Double-quoted string literal.
        if byte == b'"' {
            index += 1;
            while index < bytes.len() {
                if bytes[index] == b'\\' {
                    index += 2;
                    continue;
                }
                if bytes[index] == b'"' {
                    index += 1;
                    break;
                }
                index += 1;
            }
            continue;
        }

        // Go raw string literal or JS/TS template literal.
        if byte == b'`' && language != FoldLanguage::Rust {
            index += 1;
            while index < bytes.len() {
                if language == FoldLanguage::GenericBrace && bytes[index] == b'\\' {
                    index += 2;
                    continue;
                }
                if bytes[index] == b'`' {
                    index += 1;
                    break;
                }
                index += 1;
            }
            continue;
        }

        // Character literal vs Rust lifetime (`'a`, `'static`).
        if byte == b'\'' {
            if language == FoldLanguage::Rust {
                if let Some(end_idx) = try_skip_rust_char_literal(source, index) {
                    index = end_idx;
                    continue;
                }
                index += 1;
                continue;
            } else {
                index += 1;
                while index < bytes.len() && bytes[index] != b'\n' {
                    if bytes[index] == b'\\' {
                        index += 2;
                        continue;
                    }
                    if bytes[index] == b'\'' {
                        index += 1;
                        break;
                    }
                    index += 1;
                }
                continue;
            }
        }

        // Go grouped `import ( ... )` fold region.
        if language == FoldLanguage::Go {
            if byte == b'(' {
                let line = table.line_for_byte(index);
                let prefix = table.line_str(line).trim();
                if prefix.starts_with("import") && import_paren_start.is_none() {
                    import_paren_start = Some(line);
                }
            } else if byte == b')' {
                if let Some(start_line) = import_paren_start.take() {
                    let end_line = table.line_for_byte(index);
                    if let Some(region) = table.make_brace_region("imports", start_line, end_line) {
                        regions.push(region);
                    }
                }
            }
        }

        if byte == b'{' {
            let start_line = table.line_for_byte(index);
            let header = table.line_str(start_line).trim().to_string();
            brace_stack.push((start_line, header));
        } else if byte == b'}' {
            if let Some((start_line, header)) = brace_stack.pop() {
                let end_line = table.line_for_byte(index);
                let kind = classify_brace_header(&header, language);
                if let Some(region) = table.make_brace_region(kind, start_line, end_line) {
                    regions.push(region);
                }
            }
        }

        index += 1;
    }

    // Collect contiguous line-comment blocks (>= 3 lines) and contiguous import/use runs (>= 2 lines).
    collect_line_runs(table, language, &mut regions);

    regions
}

fn try_skip_rust_raw_string(bytes: &[u8], index: usize) -> Option<usize> {
    let mut cursor = index;
    if matches!(bytes[cursor], b'b' | b'c') && bytes.get(cursor + 1) == Some(&b'r') {
        // Ensure `b`/`c` is not the tail of an identifier.
        if cursor > 0 && (bytes[cursor - 1].is_ascii_alphanumeric() || bytes[cursor - 1] == b'_') {
            return None;
        }
        cursor += 1;
    }
    if bytes.get(cursor) != Some(&b'r') {
        return None;
    }
    if cursor > 0 && (bytes[cursor - 1].is_ascii_alphanumeric() || bytes[cursor - 1] == b'_') {
        return None;
    }
    cursor += 1;
    let mut hashes = 0usize;
    while bytes.get(cursor) == Some(&b'#') {
        hashes += 1;
        cursor += 1;
    }
    if bytes.get(cursor) != Some(&b'"') {
        return None;
    }
    cursor += 1;
    while cursor < bytes.len() {
        if bytes[cursor] == b'"' {
            let mut matched = 0usize;
            while matched < hashes && bytes.get(cursor + 1 + matched) == Some(&b'#') {
                matched += 1;
            }
            if matched == hashes {
                return Some(cursor + 1 + hashes);
            }
        }
        cursor += 1;
    }
    Some(bytes.len())
}

fn try_skip_rust_char_literal(source: &str, quote_byte: usize) -> Option<usize> {
    let rest = &source[quote_byte + 1..];
    let mut chars = rest.char_indices();
    let (_, first) = chars.next()?;
    if first == '\n' || first == '\'' {
        return None;
    }
    if first == '\\' {
        // Escaped character literal such as `'\n'`, `'\''`, `'\x7f'`, `'\u{1234}'`.
        for (offset, ch) in chars {
            if ch == '\n' {
                return None;
            }
            if ch == '\'' {
                return Some(quote_byte + 1 + offset + 1);
            }
            if offset > 12 {
                return None;
            }
        }
        return None;
    }
    // Plain single-scalar char literal `'x'`.
    if let Some((offset, '\'')) = chars.next() {
        return Some(quote_byte + 1 + offset + 1);
    }
    None
}

fn classify_brace_header(header: &str, language: FoldLanguage) -> &'static str {
    let trimmed = header.trim();
    match language {
        FoldLanguage::Go => {
            if trimmed.starts_with("func ") || trimmed.starts_with("func(") {
                "method"
            } else if trimmed.starts_with("type ")
                && (trimmed.contains("struct") || trimmed.contains("interface"))
            {
                "type"
            } else {
                "block"
            }
        }
        FoldLanguage::Rust => {
            if contains_word(trimmed, "fn") {
                "method"
            } else if contains_word(trimmed, "struct")
                || contains_word(trimmed, "enum")
                || contains_word(trimmed, "trait")
                || contains_word(trimmed, "union")
                || contains_word(trimmed, "impl")
                || contains_word(trimmed, "mod")
            {
                "type"
            } else {
                "block"
            }
        }
        FoldLanguage::GenericBrace => {
            if contains_word(trimmed, "class")
                || contains_word(trimmed, "interface")
                || contains_word(trimmed, "enum")
                || contains_word(trimmed, "record")
                || contains_word(trimmed, "struct")
                || contains_word(trimmed, "protocol")
                || contains_word(trimmed, "extension")
                || contains_word(trimmed, "actor")
                || contains_word(trimmed, "namespace")
            {
                "type"
            } else if trimmed.contains('(') && trimmed.contains(')') {
                "method"
            } else {
                "block"
            }
        }
        FoldLanguage::Python
        | FoldLanguage::Sql
        | FoldLanguage::ConfigSections
        | FoldLanguage::Markup => "block",
    }
}

fn collect_line_runs(
    table: &LineTable<'_>,
    language: FoldLanguage,
    regions: &mut Vec<JavaFoldRegionResponse>,
) {
    let line_count = table.line_count();
    let mut comment_start: Option<usize> = None;
    let mut import_start: Option<usize> = None;
    let mut import_last: usize = 0;

    for line in 0..line_count {
        let trimmed = table.line_str(line).trim();

        // Contiguous `//` comment blocks (>= 3 lines).
        if trimmed.starts_with("//") {
            if comment_start.is_none() {
                comment_start = Some(line);
            }
        } else if let Some(start) = comment_start.take() {
            if line >= start + 3 {
                if let Some(region) = table.make_inclusive_region("comment", start, line - 1) {
                    regions.push(region);
                }
            }
        }

        // Contiguous single-line imports / `use` / `#include` statements (>= 2 lines).
        let is_import_line = match language {
            FoldLanguage::Go => {
                trimmed.starts_with("import \"")
                    || trimmed.starts_with("import ") && !trimmed.contains('(')
            }
            FoldLanguage::Rust => {
                (trimmed.starts_with("use ") || trimmed.starts_with("pub use "))
                    && trimmed.ends_with(';')
            }
            FoldLanguage::GenericBrace => {
                trimmed.starts_with("import ") || trimmed.starts_with("#include ")
            }
            FoldLanguage::Python
            | FoldLanguage::Sql
            | FoldLanguage::ConfigSections
            | FoldLanguage::Markup => false,
        };
        if is_import_line {
            if import_start.is_none() {
                import_start = Some(line);
            }
            import_last = line;
        } else if !trimmed.is_empty() {
            if let Some(start) = import_start.take() {
                if import_last > start {
                    if let Some(region) = table.make_inclusive_region("imports", start, import_last)
                    {
                        regions.push(region);
                    }
                }
            }
        }
    }

    if let Some(start) = comment_start {
        if line_count >= start + 3 {
            if let Some(region) = table.make_inclusive_region("comment", start, line_count - 1) {
                regions.push(region);
            }
        }
    }
    if let Some(start) = import_start {
        if import_last > start {
            if let Some(region) = table.make_inclusive_region("imports", start, import_last) {
                regions.push(region);
            }
        }
    }
}

fn scan_python_folds(table: &LineTable<'_>) -> Vec<JavaFoldRegionResponse> {
    let mut regions = Vec::new();
    let line_count = table.line_count();
    let mut stack: Vec<(usize, usize, &'static str)> = Vec::new(); // (indent, start_line, kind)
    let mut last_non_blank_line: usize = 0;
    let mut triple_quote: Option<(&'static str, usize)> = None;
    let mut hash_comment_start: Option<usize> = None;
    let mut import_start: Option<usize> = None;
    let mut import_last: usize = 0;

    for line in 0..line_count {
        let raw = table.line_str(line);
        let trimmed = raw.trim();

        // Inside a multi-line triple-quoted string / docstring.
        if let Some((delim, start_line)) = triple_quote {
            if trimmed.contains(delim) {
                if line > start_line {
                    if let Some(region) = table.make_inclusive_region("comment", start_line, line) {
                        regions.push(region);
                    }
                }
                triple_quote = None;
            }
            if !trimmed.is_empty() {
                last_non_blank_line = line;
            }
            continue;
        }

        if trimmed.is_empty() {
            continue;
        }

        let indent = leading_indent_width(raw);

        // Contiguous `#` comment block (>= 3 lines).
        if trimmed.starts_with('#') {
            if hash_comment_start.is_none() {
                hash_comment_start = Some(line);
            }
            continue;
        } else if let Some(start) = hash_comment_start.take() {
            if line >= start + 3 {
                if let Some(region) = table.make_inclusive_region("comment", start, line - 1) {
                    regions.push(region);
                }
            }
        }

        // Contiguous top-level `import` / `from ... import` lines (>= 2 lines).
        if indent == 0 && (trimmed.starts_with("import ") || trimmed.starts_with("from ")) {
            if import_start.is_none() {
                import_start = Some(line);
            }
            import_last = line;
        } else if let Some(start) = import_start.take() {
            if import_last > start {
                if let Some(region) = table.make_inclusive_region("imports", start, import_last) {
                    regions.push(region);
                }
            }
        }

        // Close any open indentation blocks whose indent >= current line's indent.
        while let Some(&(top_indent, start_line, kind)) = stack.last() {
            if indent <= top_indent {
                stack.pop();
                if last_non_blank_line > start_line {
                    if let Some(region) =
                        table.make_inclusive_region(kind, start_line, last_non_blank_line)
                    {
                        regions.push(region);
                    }
                }
            } else {
                break;
            }
        }

        // Detect start of multi-line triple-quoted string/docstring on this line.
        if let Some(delim) = python_unclosed_triple_quote(raw) {
            triple_quote = Some((delim, line));
            last_non_blank_line = line;
            continue;
        }

        // Detect suite header ending with `:` outside trailing comments.
        let code_without_comment = strip_python_inline_comment(trimmed);
        if code_without_comment.ends_with(':') {
            let kind = if trimmed.starts_with("class ") {
                "type"
            } else if trimmed.starts_with("def ") || trimmed.starts_with("async def ") {
                "method"
            } else {
                "block"
            };
            stack.push((indent, line, kind));
        }

        last_non_blank_line = line;
    }

    // Flush open blocks at EOF.
    while let Some((_, start_line, kind)) = stack.pop() {
        if last_non_blank_line > start_line {
            if let Some(region) = table.make_inclusive_region(kind, start_line, last_non_blank_line)
            {
                regions.push(region);
            }
        }
    }
    if let Some(start) = hash_comment_start {
        if line_count >= start + 3 {
            if let Some(region) = table.make_inclusive_region("comment", start, line_count - 1) {
                regions.push(region);
            }
        }
    }
    if let Some(start) = import_start {
        if import_last > start {
            if let Some(region) = table.make_inclusive_region("imports", start, import_last) {
                regions.push(region);
            }
        }
    }

    regions
}

fn leading_indent_width(line: &str) -> usize {
    let mut width = 0usize;
    for byte in line.bytes() {
        match byte {
            b' ' => width += 1,
            b'\t' => width += 4,
            _ => break,
        }
    }
    width
}

fn strip_python_inline_comment(line: &str) -> &str {
    let bytes = line.as_bytes();
    let mut index = 0usize;
    let mut quote: Option<u8> = None;
    while index < bytes.len() {
        let byte = bytes[index];
        if let Some(q) = quote {
            if byte == b'\\' {
                index += 2;
                continue;
            }
            if byte == q {
                quote = None;
            }
        } else if byte == b'"' || byte == b'\'' {
            quote = Some(byte);
        } else if byte == b'#' {
            return line[..index].trim_end();
        }
        index += 1;
    }
    line.trim_end()
}

fn python_unclosed_triple_quote(line: &str) -> Option<&'static str> {
    let bytes = line.as_bytes();
    let mut index = 0usize;
    let mut open: Option<&'static str> = None;
    let mut single_quote: Option<u8> = None;
    while index < bytes.len() {
        if let Some(delim) = open {
            if bytes[index..].starts_with(delim.as_bytes()) {
                open = None;
                index += 3;
            } else {
                index += 1;
            }
            continue;
        }
        let byte = bytes[index];
        if let Some(q) = single_quote {
            if byte == b'\\' && index + 1 < bytes.len() {
                index += 2;
                continue;
            }
            if byte == q {
                single_quote = None;
            }
            index += 1;
            continue;
        }
        if byte == b'#' {
            break;
        }
        if bytes[index..].starts_with(b"\"\"\"") {
            open = Some("\"\"\"");
            index += 3;
            continue;
        }
        if bytes[index..].starts_with(b"'''") {
            open = Some("'''");
            index += 3;
            continue;
        }
        if byte == b'"' || byte == b'\'' {
            single_quote = Some(byte);
        }
        index += 1;
    }
    open
}

fn contains_word(haystack: &str, needle: &str) -> bool {
    haystack
        .split(|c: char| !(c.is_ascii_alphanumeric() || c == '_'))
        .any(|token| token == needle)
}

/// Single-pass SQL fold scanner covering multi-line statements, parenthesized
/// blocks (`CREATE TABLE (...)`, CTEs, subqueries), `BEGIN...END`/`CASE...END`,
/// `/*...*/` block comments, and consecutive `--` comment blocks.
fn scan_sql_folds(table: &LineTable<'_>) -> Vec<JavaFoldRegionResponse> {
    let mut regions = Vec::new();
    let bytes = table.source.as_bytes();
    let mut index = 0usize;
    let mut paren_stack: Vec<usize> = Vec::new();
    let mut block_stack: Vec<usize> = Vec::new();
    let mut stmt_start_line: Option<usize> = None;
    let mut stmt_last_code_line: usize = 0;

    // Collect consecutive `--` comment blocks first.
    let mut comment_start: Option<usize> = None;
    let mut comment_end: usize = 0;
    for line in 0..table.line_count() {
        let trimmed = table.line_str(line).trim();
        if trimmed.starts_with("--") {
            if comment_start.is_none() {
                comment_start = Some(line);
            }
            comment_end = line;
        } else if let Some(start) = comment_start.take() {
            if comment_end > start {
                let count = comment_end - start + 1;
                if let Some(region) = table.make_inclusive_region_with_summary(
                    "comment",
                    start,
                    comment_end,
                    Some(format!("-- … ({count} lines)")),
                ) {
                    regions.push(region);
                }
            }
        }
    }
    if let Some(start) = comment_start {
        if comment_end > start {
            let count = comment_end - start + 1;
            if let Some(region) = table.make_inclusive_region_with_summary(
                "comment",
                start,
                comment_end,
                Some(format!("-- … ({count} lines)")),
            ) {
                regions.push(region);
            }
        }
    }

    while index < bytes.len() {
        let byte = bytes[index];
        let next = bytes.get(index + 1).copied().unwrap_or(0);

        // Skip whitespace without starting a statement.
        if byte.is_ascii_whitespace() {
            index += 1;
            continue;
        }

        // Single-line SQL comment `-- ...`
        if byte == b'-' && next == b'-' {
            index += 2;
            while index < bytes.len() && bytes[index] != b'\n' {
                index += 1;
            }
            continue;
        }

        // Block comment `/* ... */`
        if byte == b'/' && next == b'*' {
            let start_byte = index;
            index += 2;
            while index + 1 < bytes.len() && !(bytes[index] == b'*' && bytes[index + 1] == b'/') {
                index += 1;
            }
            index = (index + 2).min(bytes.len());
            let start_line = table.line_for_byte(start_byte);
            let end_line = table.line_for_byte(index.saturating_sub(1));
            if let Some(region) = table.make_inclusive_region_with_summary(
                "comment",
                start_line,
                end_line,
                Some("/* … */".to_string()),
            ) {
                regions.push(region);
            }
            continue;
        }

        let current_line = table.line_for_byte(index);
        if stmt_start_line.is_none() && byte != b';' {
            stmt_start_line = Some(current_line);
        }

        // Quoted strings / identifiers: `'...'`, `"..."`, `` `...` ``
        if byte == b'\'' || byte == b'"' || byte == b'`' {
            let quote = byte;
            index += 1;
            while index < bytes.len() {
                if bytes[index] == b'\\' && quote != b'"' && index + 1 < bytes.len() {
                    index += 2;
                    continue;
                }
                if bytes[index] == quote {
                    if index + 1 < bytes.len() && bytes[index + 1] == quote {
                        index += 2;
                        continue;
                    }
                    index += 1;
                    break;
                }
                index += 1;
            }
            stmt_last_code_line = table.line_for_byte(index.saturating_sub(1));
            continue;
        }

        // PostgreSQL dollar-quoted body `$tag$ ... $tag$`
        if byte == b'$' {
            if let Some((tag_end, body_start_line)) = match_sql_dollar_tag(bytes, index, table) {
                let tag = &bytes[index..tag_end];
                let mut cursor = tag_end;
                while cursor + tag.len() <= bytes.len() {
                    if &bytes[cursor..cursor + tag.len()] == tag {
                        cursor += tag.len();
                        break;
                    }
                    cursor += 1;
                }
                let end_line = table.line_for_byte(cursor.saturating_sub(1));
                if let Some(region) = table.make_brace_region_with_summary(
                    "block",
                    body_start_line,
                    end_line,
                    Some("$$ … $$".to_string()),
                ) {
                    regions.push(region);
                }
                stmt_last_code_line = end_line;
                index = cursor;
                continue;
            }
        }

        // Parenthesized blocks: `( ... )`
        if byte == b'(' {
            paren_stack.push(current_line);
            stmt_last_code_line = current_line;
            index += 1;
            continue;
        }
        if byte == b')' {
            stmt_last_code_line = current_line;
            if let Some(open_line) = paren_stack.pop() {
                if let Some(region) = table.make_brace_region_with_summary(
                    "block",
                    open_line,
                    current_line,
                    Some("( … )".to_string()),
                ) {
                    regions.push(region);
                }
            }
            index += 1;
            continue;
        }

        // Statement terminator `;`
        if byte == b';' {
            if let Some(start_line) = stmt_start_line.take() {
                let end_line = current_line.max(stmt_last_code_line);
                if end_line > start_line && block_stack.is_empty() && paren_stack.is_empty() {
                    let summary = sql_statement_summary(
                        table.line_str(start_line),
                        end_line - start_line + 1,
                    );
                    if let Some(region) = table.make_inclusive_region_with_summary(
                        "method",
                        start_line,
                        end_line,
                        Some(summary),
                    ) {
                        regions.push(region);
                    }
                }
            }
            index += 1;
            continue;
        }

        // SQL keywords: `BEGIN`, `CASE`, `END`
        if byte.is_ascii_alphabetic() || byte == b'_' {
            let word_start = index;
            index += 1;
            while index < bytes.len()
                && (bytes[index].is_ascii_alphanumeric() || bytes[index] == b'_')
            {
                index += 1;
            }
            let word = &table.source[word_start..index];
            stmt_last_code_line = current_line;
            if word.eq_ignore_ascii_case("CASE")
                || (word.eq_ignore_ascii_case("BEGIN")
                    && !is_sql_transaction_begin(table.source, index))
            {
                block_stack.push(current_line);
            } else if word.eq_ignore_ascii_case("END") {
                if let Some(open_line) = block_stack.pop() {
                    if let Some(region) = table.make_brace_region_with_summary(
                        "block",
                        open_line,
                        current_line,
                        Some("… END".to_string()),
                    ) {
                        regions.push(region);
                    }
                }
            }
            continue;
        }

        stmt_last_code_line = current_line;
        index += 1;
    }

    // Emit final statement without trailing semicolon if it spans multiple lines.
    if let Some(start_line) = stmt_start_line {
        if stmt_last_code_line > start_line {
            let summary = sql_statement_summary(
                table.line_str(start_line),
                stmt_last_code_line - start_line + 1,
            );
            if let Some(region) = table.make_inclusive_region_with_summary(
                "method",
                start_line,
                stmt_last_code_line,
                Some(summary),
            ) {
                regions.push(region);
            }
        }
    }

    regions
}

fn match_sql_dollar_tag(
    bytes: &[u8],
    start: usize,
    table: &LineTable<'_>,
) -> Option<(usize, usize)> {
    let mut cursor = start + 1;
    while cursor < bytes.len()
        && (bytes[cursor].is_ascii_alphanumeric() || bytes[cursor] == b'_')
        && cursor - start <= 32
    {
        cursor += 1;
    }
    if cursor < bytes.len() && bytes[cursor] == b'$' {
        Some((cursor + 1, table.line_for_byte(start)))
    } else {
        None
    }
}

/// Returns `true` when `BEGIN` starts an SQL transaction (`BEGIN;`,
/// `BEGIN TRANSACTION;`, `BEGIN WORK;`, `BEGIN DEFERRED;`, etc.) rather than a
/// procedural `BEGIN ... END` compound block.
fn is_sql_transaction_begin(source: &str, after_begin: usize) -> bool {
    let bytes = source.as_bytes();
    let mut i = after_begin;
    while i < bytes.len() {
        let b = bytes[i];
        if b.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        if b == b'-' && bytes.get(i + 1) == Some(&b'-') {
            i += 2;
            while i < bytes.len() && bytes[i] != b'\n' {
                i += 1;
            }
            continue;
        }
        if b == b'/' && bytes.get(i + 1) == Some(&b'*') {
            i += 2;
            while i + 1 < bytes.len() && !(bytes[i] == b'*' && bytes[i + 1] == b'/') {
                i += 1;
            }
            i = (i + 2).min(bytes.len());
            continue;
        }
        break;
    }
    if i >= bytes.len() || bytes[i] == b';' {
        return true;
    }
    if bytes[i].is_ascii_alphabetic() || bytes[i] == b'_' {
        let start = i;
        while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_') {
            i += 1;
        }
        let next_word = &source[start..i];
        return matches!(
            next_word.to_ascii_uppercase().as_str(),
            "TRANSACTION"
                | "TRAN"
                | "WORK"
                | "DEFERRED"
                | "IMMEDIATE"
                | "EXCLUSIVE"
                | "ISOLATION"
                | "READ"
                | "DISTRIBUTED"
        );
    }
    false
}

fn sql_statement_summary(first_line: &str, line_count: usize) -> String {
    let trimmed = first_line.trim();
    let mut words = trimmed.split_whitespace();
    let first = words.next().unwrap_or("SQL");
    let second = words.next();
    let third = words.next();
    match (first.to_ascii_uppercase().as_str(), second, third) {
        ("CREATE" | "ALTER" | "DROP", Some(kind), Some(name)) => {
            let clean_name = name.trim_end_matches(['(', ';']);
            format!("{first} {kind} {clean_name} … ({line_count} lines)")
        }
        ("SELECT" | "WITH" | "INSERT" | "UPDATE" | "DELETE", _, _) => {
            format!("… ({line_count} lines)")
        }
        _ => format!("… ({line_count} lines)"),
    }
}

/// Folds INI / CONF / Properties / `.editorconfig` / `.gitconfig` `[section]`
/// headers and consecutive `#` or `;` comment blocks.
fn scan_config_section_folds(table: &LineTable<'_>) -> Vec<JavaFoldRegionResponse> {
    let mut regions = Vec::new();
    let count = table.line_count();
    let mut section_start: Option<(usize, String, usize)> = None;
    let mut comment_start: Option<usize> = None;
    let mut comment_end = 0usize;

    for line in 0..count {
        let trimmed = table.line_str(line).trim();
        let is_comment = trimmed.starts_with('#') || trimmed.starts_with(';');
        if is_comment {
            if comment_start.is_none() {
                comment_start = Some(line);
            }
            comment_end = line;
        } else if let Some(start) = comment_start.take() {
            if comment_end > start {
                let lines = comment_end - start + 1;
                if let Some(region) = table.make_inclusive_region_with_summary(
                    "comment",
                    start,
                    comment_end,
                    Some(format!("# … ({lines} lines)")),
                ) {
                    regions.push(region);
                }
            }
        }

        if trimmed.starts_with('[') && trimmed.ends_with(']') && trimmed.len() >= 3 {
            if let Some((start_line, header, entry_count)) = section_start.take() {
                let mut end_line = line.saturating_sub(1);
                while end_line > start_line && table.line_str(end_line).trim().is_empty() {
                    end_line -= 1;
                }
                let summary = format!("{header} … {entry_count} keys");
                if let Some(region) = table.make_inclusive_region_with_summary(
                    "object",
                    start_line,
                    end_line,
                    Some(summary),
                ) {
                    regions.push(region);
                }
            }
            section_start = Some((line, trimmed.to_string(), 0));
        } else if !trimmed.is_empty() && !is_comment {
            if let Some((_, _, ref mut entries)) = section_start {
                *entries += 1;
            }
        }
    }

    if let Some(start) = comment_start {
        if comment_end > start {
            let lines = comment_end - start + 1;
            if let Some(region) = table.make_inclusive_region_with_summary(
                "comment",
                start,
                comment_end,
                Some(format!("# … ({lines} lines)")),
            ) {
                regions.push(region);
            }
        }
    }
    if let Some((start_line, header, entry_count)) = section_start {
        let mut end_line = count.saturating_sub(1);
        while end_line > start_line && table.line_str(end_line).trim().is_empty() {
            end_line -= 1;
        }
        let summary = format!("{header} … {entry_count} keys");
        if let Some(region) =
            table.make_inclusive_region_with_summary("object", start_line, end_line, Some(summary))
        {
            regions.push(region);
        }
    }
    regions
}

/// Folds multi-line HTML / Vue / Svelte element tags and `<!-- ... -->` comments.
fn scan_markup_folds(table: &LineTable<'_>) -> Vec<JavaFoldRegionResponse> {
    const HTML_VOID_ELEMENTS: &[&str] = &[
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
        "source", "track", "wbr",
    ];

    let mut regions = Vec::new();
    let bytes = table.source.as_bytes();
    let mut stack: Vec<(String, usize)> = Vec::new();
    let mut index = 0usize;

    while index < bytes.len() {
        if bytes[index] != b'<' {
            index += 1;
            continue;
        }
        if bytes[index..].starts_with(b"<!--") {
            let start_line = table.line_for_byte(index);
            let search = &table.source[index + 4..];
            let end_offset = search
                .find("-->")
                .map(|pos| index + 4 + pos + 3)
                .unwrap_or(bytes.len());
            let end_line = table.line_for_byte(end_offset.saturating_sub(1));
            if let Some(region) = table.make_inclusive_region_with_summary(
                "comment",
                start_line,
                end_line,
                Some("<!-- … -->".to_string()),
            ) {
                regions.push(region);
            }
            index = end_offset;
            continue;
        }
        if index + 1 >= bytes.len() {
            break;
        }
        let next = bytes[index + 1];
        if next == b'!' || next == b'?' {
            if let Some(rel) = table.source[index + 2..].find('>') {
                index = index + 2 + rel + 1;
            } else {
                break;
            }
            continue;
        }

        let is_closing = next == b'/';
        let name_start = if is_closing { index + 2 } else { index + 1 };
        if name_start >= bytes.len()
            || !(bytes[name_start].is_ascii_alphabetic() || bytes[name_start] == b'_')
        {
            index += 1;
            continue;
        }
        let mut name_end = name_start + 1;
        while name_end < bytes.len()
            && (bytes[name_end].is_ascii_alphanumeric()
                || matches!(bytes[name_end], b'-' | b':' | b'_' | b'.'))
        {
            name_end += 1;
        }
        let tag_name = table.source[name_start..name_end].to_ascii_lowercase();

        // Scan forward to `>` while respecting quoted attribute values.
        let mut cursor = name_end;
        let mut quote: Option<u8> = None;
        let mut gt_pos = None;
        while cursor < bytes.len() {
            let b = bytes[cursor];
            if let Some(q) = quote {
                if b == q {
                    quote = None;
                }
            } else if b == b'"' || b == b'\'' {
                quote = Some(b);
            } else if b == b'>' {
                gt_pos = Some(cursor);
                break;
            }
            cursor += 1;
        }
        let Some(gt) = gt_pos else {
            break;
        };

        let tag_start_line = table.line_for_byte(index);
        let tag_end_line = table.line_for_byte(gt);
        let is_self_closing = !is_closing && gt > name_start && bytes[gt - 1] == b'/';
        if is_closing {
            if let Some(pos) = stack.iter().rposition(|(name, _)| *name == tag_name) {
                let (matched_name, open_line) = stack.remove(pos);
                stack.truncate(pos);
                if let Some(region) = table.make_brace_region_with_summary(
                    "block",
                    open_line,
                    tag_end_line,
                    Some(format!("<{matched_name}> … </{matched_name}>")),
                ) {
                    regions.push(region);
                }
            }
            index = gt + 1;
            continue;
        }

        // Raw-text elements (`<script>` and `<style>`) contain JS/CSS that may
        // embed `<...>` strings or comparisons. Skip directly to their matching
        // closing tag instead of parsing raw script/style contents as HTML tags.
        if !is_self_closing && matches!(tag_name.as_str(), "script" | "style") {
            let close_needle = format!("</{tag_name}");
            let body_start = gt + 1;
            if let Some((close_start, close_gt)) =
                find_raw_element_close(table.source, body_start, &close_needle)
            {
                let close_line = table.line_for_byte(close_start);
                if let Some(region) = table.make_brace_region_with_summary(
                    "block",
                    tag_start_line,
                    close_line,
                    Some(format!("<{tag_name}> … </{tag_name}>")),
                ) {
                    regions.push(region);
                }
                index = close_gt + 1;
                continue;
            }
            // Unclosed raw-text tag: stop scanning so trailing JS/CSS isn't parsed as HTML.
            break;
        }

        if !is_self_closing && !HTML_VOID_ELEMENTS.contains(&tag_name.as_str()) {
            stack.push((tag_name, tag_start_line));
        }

        index = gt + 1;
    }

    regions
}

fn find_raw_element_close(
    source: &str,
    from: usize,
    close_needle_lower: &str,
) -> Option<(usize, usize)> {
    let bytes = source.as_bytes();
    let needle = close_needle_lower.as_bytes();
    let mut i = from;
    while i + needle.len() < bytes.len() {
        if bytes[i] == b'<' && bytes[i..i + needle.len()].eq_ignore_ascii_case(needle) {
            let after = i + needle.len();
            if after < bytes.len() && (bytes[after] == b'>' || bytes[after].is_ascii_whitespace()) {
                let mut gt = after;
                while gt < bytes.len() && bytes[gt] != b'>' {
                    gt += 1;
                }
                if gt < bytes.len() {
                    return Some((i, gt));
                }
            }
        }
        i += 1;
    }
    None
}

fn finalize_regions(regions: Vec<JavaFoldRegionResponse>) -> Vec<JavaFoldRegionResponse> {
    let mut by_span = BTreeMap::<(usize, usize), JavaFoldRegionResponse>::new();
    for region in regions {
        let key = (region.start_line, region.end_line);
        let replace = match by_span.get(&key) {
            None => true,
            Some(existing) => kind_priority(&region.kind) > kind_priority(&existing.kind),
        };
        if replace {
            by_span.insert(key, region);
        }
    }
    let mut result: Vec<JavaFoldRegionResponse> = by_span.into_values().collect();
    result.sort_by(|left, right| {
        left.start_line
            .cmp(&right.start_line)
            .then_with(|| right.end_line.cmp(&left.end_line))
    });
    result
}

fn kind_priority(kind: &str) -> u8 {
    match kind {
        "imports" => 5,
        "type" => 4,
        "method" => 3,
        "comment" => 2,
        _ => 1,
    }
}
