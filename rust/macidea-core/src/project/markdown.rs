//! Rendering and sanitization for the Markdown dialect shared by every frontend.
//!
//! Uses `comrak` for GFM/math/alerts/footnotes, `syntect` + `two-face` for
//! zero-JavaScript server-side syntax highlighting with semantic CSS classes,
//! and `ammonia` as the final HTML sanitization boundary.

mod bounded;
use crate::protocol::{cancellation, CoreError};
use ammonia::Builder;
use bounded::{format_and_clean, RenderState, HIGHLIGHT_BUDGET, MAX_LINE_BYTES};
use comrak::adapters::SyntaxHighlighterAdapter;
use comrak::options::Plugins;
use comrak::{parse_document, Arena, Options};
use serde::{Deserialize, Serialize};
use std::borrow::Cow;
use std::collections::{HashMap, HashSet};
use std::fmt;
use std::sync::OnceLock;
use syntect::html::{ClassStyle, ClassedHTMLGenerator};
use syntect::parsing::SyntaxSet;
use syntect::util::LinesWithEndings;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
/// Markdown source to render with the shared dialect.
pub struct MarkdownRenderRequest {
    pub source: String,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
/// Sanitized HTML safe for embedding in host previews.
pub struct MarkdownRenderResponse {
    pub html: String,
}

/// Shared extended syntax set (bat/delta collection covering Go, Rust, Python,
/// TypeScript, YAML, TOML, SQL, Diff, Dockerfile, and 150+ grammars).
static SYNTAX_SET: OnceLock<SyntaxSet> = OnceLock::new();

fn syntax_set() -> &'static SyntaxSet {
    SYNTAX_SET.get_or_init(two_face::syntax::extra_newlines)
}

/// Comrak adapter emitting semantic `syn-*` spans via `syntect` + `two-face`
/// while preserving diagram/math fences verbatim for WebView renderers.
struct SyntectCodeBlockAdapter<'a>(&'a RenderState<'a>);

impl SyntectCodeBlockAdapter<'_> {
    fn is_passthrough_language(lang: &str) -> bool {
        matches!(
            lang.trim().to_ascii_lowercase().as_str(),
            "mermaid" | "markmap" | "plantuml" | "math"
        )
    }

    fn normalize_lang_token(lang: &str) -> &str {
        let token = lang.split_whitespace().next().unwrap_or("").trim();
        match token.to_ascii_lowercase().as_str() {
            "golang" => "go",
            "rs" => "rust",
            "py" | "python3" => "python",
            "ts" => "ts",
            "tsx" => "tsx",
            "js" => "js",
            "jsx" => "jsx",
            "sh" | "zsh" | "shell" => "bash",
            "yml" => "yaml",
            "jsonc" | "json5" => "json",
            "dockerfile" => "Dockerfile",
            _ => token,
        }
    }
}

impl SyntaxHighlighterAdapter for SyntectCodeBlockAdapter<'_> {
    fn write_highlighted(
        &self,
        output: &mut dyn fmt::Write,
        lang: Option<&str>,
        code: &str,
    ) -> fmt::Result {
        let raw_lang = lang.unwrap_or("").trim();
        if raw_lang.is_empty()
            || Self::is_passthrough_language(raw_lang)
            || code.len() > HIGHLIGHT_BUDGET
            || code.lines().any(|line| line.len() > MAX_LINE_BYTES)
        {
            return self.0.write_plain_code(output, code);
        }
        let ss = syntax_set();
        let token = Self::normalize_lang_token(raw_lang);
        let syntax = ss
            .find_syntax_by_token(token)
            .or_else(|| ss.find_syntax_by_name(token))
            .or_else(|| ss.find_syntax_by_extension(token));
        let Some(syntax) = syntax else {
            return self.0.write_plain_code(output, code);
        };

        if !self.0.reserve_highlight(code.len()) {
            return self.0.write_plain_code(output, code);
        }
        let mut generator = ClassedHTMLGenerator::new_with_class_style(
            syntax,
            ss,
            ClassStyle::SpacedPrefixed { prefix: "syn-" },
        );
        for (line_index, line) in LinesWithEndings::from(code).enumerate() {
            if line_index % 64 == 0 {
                self.0.checkpoint()?;
            }
            if generator
                .parse_html_for_line_which_includes_newline(line)
                .is_err()
            {
                return self.0.write_plain_code(output, code);
            }
        }
        let highlighted = generator.finalize();
        if highlighted.len() > HIGHLIGHT_BUDGET {
            return self.0.write_plain_code(output, code);
        }
        output.write_str(&highlighted)
    }

    fn write_pre_tag(
        &self,
        output: &mut dyn fmt::Write,
        attributes: HashMap<&'static str, Cow<'_, str>>,
    ) -> fmt::Result {
        output.write_str("<pre")?;
        let mut sorted: Vec<(&&'static str, &Cow<'_, str>)> = attributes.iter().collect();
        sorted.sort_by(|a, b| a.0.cmp(b.0));
        for (key, value) in sorted {
            output.write_char(' ')?;
            output.write_str(key)?;
            output.write_str("=\"")?;
            write_html_escaped(output, value.as_ref())?;
            output.write_char('"')?;
        }
        output.write_char('>')
    }

    fn write_code_tag(
        &self,
        output: &mut dyn fmt::Write,
        attributes: HashMap<&'static str, Cow<'_, str>>,
    ) -> fmt::Result {
        output.write_str("<code")?;
        let mut sorted: Vec<(&&'static str, &Cow<'_, str>)> = attributes.iter().collect();
        sorted.sort_by(|a, b| a.0.cmp(b.0));
        for (key, value) in sorted {
            output.write_char(' ')?;
            output.write_str(key)?;
            output.write_str("=\"")?;
            write_html_escaped(output, value.as_ref())?;
            output.write_char('"')?;
        }
        output.write_char('>')
    }
}

fn write_html_escaped(output: &mut dyn fmt::Write, text: &str) -> fmt::Result {
    comrak::html::escape(output, text)
}

/// Renders the shared Markdown dialect used by every MacIDEA frontend.
///
/// Raw HTML is deliberately enabled in Comrak so useful document elements such
/// as `<details>` survive parsing, then Ammonia sanitizes bounded HTML fragments. This keeps formatting HTML while removing executable content,
/// event handlers, embeds, and unsafe URL schemes.
pub fn render(request: MarkdownRenderRequest) -> Result<MarkdownRenderResponse, CoreError> {
    let options = markdown_options();
    let arena = Arena::new();
    // Comrak provides no callbacks during parsing; formatting and sanitization
    // below provide their own finer-grained cooperative checkpoints.
    cancellation::check()?;
    let root = parse_document(&arena, &request.source, &options);
    cancellation::check()?;
    let state = RenderState::new(&request.source);
    let adapter = SyntectCodeBlockAdapter(&state);
    let mut plugins = Plugins::default();
    plugins.render.codefence_syntax_highlighter = Some(&adapter);
    let html = format_and_clean(root, &options, &plugins, &state)?;
    Ok(MarkdownRenderResponse { html })
}

fn markdown_options() -> Options<'static> {
    let mut options = Options::default();
    options.extension.strikethrough = true;
    // The final Ammonia pass is the security boundary. Leaving tagfilter off
    // lets it remove dangerous raw elements together with their contents
    // instead of turning a script body into visible escaped text first.
    options.extension.tagfilter = false;
    options.extension.table = true;
    options.extension.autolink = true;
    options.extension.tasklist = true;
    options.extension.superscript = true;
    options.extension.subscript = true;
    options.extension.cjk_friendly_emphasis = true;
    options.extension.footnotes = true;
    options.extension.inline_footnotes = true;
    options.extension.description_lists = true;
    options.extension.front_matter_delimiter = Some("---".to_owned());
    options.extension.alerts = true;
    options.extension.math_dollars = true;
    options.extension.math_latex = true;
    options.extension.math_code = true;
    options.extension.shortcodes = true;
    options.extension.header_id_prefix = Some("macidea-heading-".to_owned());
    options.extension.header_id_prefix_in_href = true;
    options.parse.smart = true;
    options.render.r#unsafe = true;
    options.render.sourcepos = true;
    options.render.tasklist_classes = true;

    options
}

fn sanitizer() -> &'static Builder<'static> {
    static SANITIZER: OnceLock<Builder<'static>> = OnceLock::new();
    SANITIZER.get_or_init(|| {
        let mut sanitizer = Builder::default();
        sanitizer
            .add_tags(&["section", "tfoot", "input", "audio", "video", "source"])
            .add_generic_attributes(&["class", "id"])
            .generic_attribute_prefixes(HashSet::from(["data-", "aria-"]))
            .add_tag_attributes("a", &["target"])
            .add_tag_attributes("details", &["open"])
            .add_tag_attributes("img", &["loading"])
            .add_tag_attributes("input", &["type", "checked", "disabled"])
            .add_tag_attributes(
                "audio",
                &["src", "controls", "autoplay", "loop", "muted", "preload"],
            )
            .add_tag_attributes(
                "video",
                &[
                    "src",
                    "controls",
                    "autoplay",
                    "loop",
                    "muted",
                    "poster",
                    "preload",
                    "width",
                    "height",
                    "playsinline",
                ],
            )
            .add_tag_attributes("source", &["src", "type", "media"]);

        sanitizer
    })
}

#[cfg(test)]
mod tests {
    use super::{render, MarkdownRenderRequest};

    fn html(source: &str) -> String {
        render(MarkdownRenderRequest {
            source: source.to_owned(),
        })
        .unwrap()
        .html
    }

    #[test]
    fn renders_gfm_footnotes_alerts_math_and_shortcodes() {
        let output = html(
            "# Preview\n\n| A | B |\n| - | - |\n| 1 | 2 |\n\n- [x] Ready\n\n~~old~~ :smile: $x^2$ note[^1]\n\n[^1]: Footnote\n\n> [!NOTE]\n> Local only\n",
        );

        assert!(output.contains("<table"));
        assert!(output.contains("type=\"checkbox\""));
        assert!(output.contains("checked=\"\""));
        assert!(output.contains("task-list-item"));
        assert!(output.contains("<del"));
        assert!(output.contains("😄"));
        assert!(output.contains("data-math-style=\"inline\""));
        assert!(output.contains("class=\"footnotes\""));
        assert!(output.contains("markdown-alert-note"));
        assert!(output.contains("id=\"macidea-heading-preview\""));
    }

    #[test]
    fn highlights_code_blocks_with_syntect_and_supports_cjk_emphasis() {
        let output =
            html("中文**（加粗）**测试\n\n```rust\nfn main() {\n    println!(\"hi\");\n}\n```\n");

        assert!(output.contains("<strong"));
        assert!(output.contains("（加粗）</strong>"));
        assert!(output.contains("class=\"syn-"));
        assert!(output.contains("language-rust"));
    }

    #[test]
    fn preserves_diagram_languages_but_does_not_special_case_plantuml() {
        let output = html(
            "```mermaid\ngraph TD; A-->B\n```\n\n```markmap\n# Root\n```\n\n```plantuml\nAlice -> Bob\n```\n",
        );

        assert!(output.contains("class=\"language-mermaid\""));
        assert!(output.contains("class=\"language-markmap\""));
        assert!(output.contains("class=\"language-plantuml\""));
        assert!(output.contains("Alice -&gt; Bob"));
        assert!(!output.contains("plantuml.com"));
        assert!(!output.contains("plantuml-server"));
    }

    #[test]
    fn strips_executable_html_embeds_and_unsafe_urls() {
        let output = html(
            r#"<script>alert('x')</script>
<style>body { display: none }</style>
<iframe src="https://example.com"></iframe>
<object data="file:///tmp/secret"></object>
<img src="x" onerror="alert(1)">
<a href="javascript:alert(1)" onclick="alert(2)">unsafe</a>
<a href="file:///tmp/secret">file</a>"#,
        );

        assert!(!output.contains("<script"));
        assert!(!output.contains("alert('x')"));
        assert!(!output.contains("<style"));
        assert!(!output.contains("display: none"));
        assert!(!output.contains("<iframe"));
        assert!(!output.contains("<object"));
        assert!(!output.contains("onerror"));
        assert!(!output.contains("onclick"));
        assert!(!output.contains("javascript:"));
        assert!(!output.contains("file:///"));
    }

    #[test]
    fn keeps_safe_raw_html_and_hides_front_matter() {
        let output = html(
            "---\ntitle: Hidden\n---\n\n<details open><summary>More</summary><mark>Safe</mark></details>\n",
        );

        assert!(!output.contains("title: Hidden"));
        assert!(output.contains("<details"));
        assert!(output.contains("<summary>More</summary>"));
        assert!(output.contains("<mark>Safe</mark>"));
    }
    #[test]
    fn compressed_code_preserves_full_text_with_bounded_expansion() {
        let code = "const x=42;".repeat(5300) + "</code><script>x</script>&界";
        let rendered = html(&format!("```js\n{code}\n```"));
        let escaped = code
            .replace('&', "&amp;")
            .replace('<', "&lt;")
            .replace('>', "&gt;");
        assert!(rendered.contains(&format!(">{escaped}\n</code></pre>")));
        assert!(rendered.len() <= 3 * code.len());
        assert!(!rendered.contains("syn-"));
    }

    #[test]
    fn giant_escaped_fence_keeps_nested_structure_and_sanitizes_all_attributes() {
        let code = "<tag>&界".repeat(48 * 1024);
        let rendered = html(&format!(
            "<details open onclick='unsafe()'>\n\n> ```js\n> {code}\n> ```\n\n</details>"
        ));
        assert!(rendered.contains("<details open=\"\">"));
        assert!(rendered.contains("<blockquote"));
        assert!(rendered.contains(&format!(
            ">{}\n</code></pre>",
            "&lt;tag&gt;&amp;界".repeat(48 * 1024)
        )));
        assert!(!rendered.contains("onclick"));
        assert!(!rendered.contains("data-macidea-code"));
    }

    #[test]
    fn oversized_raw_pre_uses_escaped_text_without_affecting_adjacent_blocks() {
        let body = "b".repeat(300 * 1024);
        let output = html(&format!(
            "# Before\n\n<pre onclick='x'>{body}</pre>\n\n# After"
        ));
        assert!(output.contains("id=\"macidea-heading-before\""));
        assert!(output.contains("id=\"macidea-heading-after\""));
        assert!(output.contains(&format!("<pre>&lt;pre onclick='x'&gt;{body}&lt;/pre&gt;")));
        assert!(!output.contains("<pre onclick"));
    }
    #[test]
    fn cumulative_budget_is_shared_by_all_fences_in_the_document() {
        let code = format!("{}\n", "x".repeat(4095));
        let fence = format!("```txt\n{code}```\n\n");
        let output = html(&format!(
            "{}```rust\nfn budget_spent() {{}}\n```",
            fence.repeat(64)
        ));
        assert_eq!(output.matches("class=\"language-txt\"").count(), 64);
        assert!(output.contains("class=\"syn-"));
        assert!(output.contains(">fn budget_spent() {}\n</code></pre>"));
    }
}
