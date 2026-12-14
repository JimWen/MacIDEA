//! Cooperative formatting, bounded HTML sanitization and escaped code passthrough.

use super::{sanitizer, write_html_escaped};
use crate::protocol::{cancellation, CoreError, ErrorCode};
use comrak::nodes::Node;
use comrak::options::Plugins;
use comrak::{format_html_with_plugins, Options};
use html5ever::tokenizer::states::RawKind;
use html5ever::tokenizer::{
    BufferQueue, EndTag, StartTag, Token, TokenSink, TokenSinkResult, Tokenizer,
};
use html5ever::LocalName;
use sha2::{Digest, Sha256};
use std::cell::{Cell, RefCell};
use std::fmt::{self, Write};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

pub(super) const HIGHLIGHT_BUDGET: usize = 256 * 1024;
pub(super) const MAX_LINE_BYTES: usize = 4096;
const CLEAN_LIMIT: usize = 256 * 1024;
const CHECK_BYTES: usize = 4096;

/// Shared by Comrak's Send + Sync code adapter and the fallible output writer.
pub(super) struct RenderState<'a> {
    source: &'a str,
    abort_error: Arc<Mutex<Option<CoreError>>>,
    highlighted_bytes: AtomicUsize,
    /// Materialized only for a large fence. The digest binds slots to this
    /// document without adding nondeterminism to malformed raw HTML.
    slot_prefix: OnceLock<String>,
    escaped_code: Mutex<Vec<Option<String>>>,
}

impl<'a> RenderState<'a> {
    pub(super) fn new(source: &'a str) -> Self {
        Self {
            source,
            abort_error: Arc::default(),
            highlighted_bytes: AtomicUsize::new(0),
            slot_prefix: OnceLock::new(),
            escaped_code: Mutex::default(),
        }
    }

    pub(super) fn checkpoint(&self) -> fmt::Result {
        cancellation::check().map_err(|error| {
            self.abort_error.lock().unwrap().get_or_insert(error);
            fmt::Error
        })
    }

    fn format_error(&self, _: fmt::Error) -> CoreError {
        self.abort_error.lock().unwrap().take().unwrap_or_else(|| {
            CoreError::new(ErrorCode::Unknown, "Could not format Markdown preview")
        })
    }

    pub(super) fn reserve_highlight(&self, len: usize) -> bool {
        let used = self.highlighted_bytes.fetch_add(len, Ordering::Relaxed);
        used <= HIGHLIGHT_BUDGET.saturating_sub(len)
    }

    pub(super) fn write_plain_code(&self, output: &mut dyn Write, code: &str) -> fmt::Result {
        if code.len() < MAX_LINE_BYTES {
            return write_html_escaped(output, code);
        }
        // Keep only escaped character data out of the DOM parser. All enclosing
        // elements and attributes still go through the normal sanitizer.
        let mut escaped = String::with_capacity(code.len());
        for chunk in utf8_chunks(code, CHECK_BYTES) {
            self.checkpoint()?;
            write_html_escaped(&mut escaped, chunk)?;
        }
        if self.slot_prefix.get().is_none() {
            let mut hash = Sha256::new();
            for chunk in self.source.as_bytes().chunks(CHECK_BYTES) {
                self.checkpoint()?;
                hash.update(chunk);
            }
            let _ = self
                .slot_prefix
                .set(format!("<span data-macidea-code=\"{:x}-", hash.finalize()));
        }
        let mut slots = self.escaped_code.lock().unwrap();
        let index = slots.len();
        slots.push(Some(escaped));
        write!(
            output,
            "{}{}\"></span>",
            self.slot_prefix.get().unwrap(),
            index
        )
    }
}

// A UTF-8 scalar may straddle the byte boundary; every returned str is valid.
fn utf8_chunks(mut text: &str, limit: usize) -> impl Iterator<Item = &str> {
    std::iter::from_fn(move || {
        if text.is_empty() {
            return None;
        }
        let mut end = limit.min(text.len());
        while !text.is_char_boundary(end) {
            end -= 1;
        }
        let (chunk, remaining) = text.split_at(end);
        text = remaining;
        Some(chunk)
    })
}

struct CancelAwareWrite<'a> {
    buffer: String,
    bytes_until_check: usize,
    state: &'a RenderState<'a>,
}

impl Write for CancelAwareWrite<'_> {
    fn write_str(&mut self, mut text: &str) -> fmt::Result {
        while text.len() >= self.bytes_until_check {
            self.state.checkpoint()?;
            let mut end = self.bytes_until_check;
            while !text.is_char_boundary(end) {
                end -= 1;
            }
            self.buffer.push_str(&text[..end]);
            text = &text[end..];
            self.bytes_until_check = CHECK_BYTES;
        }
        self.buffer.push_str(text);
        self.bytes_until_check -= text.len();
        Ok(())
    }
}

pub(super) fn format_and_clean(
    root: Node<'_>,
    options: &Options,
    plugins: &Plugins,
    state: &RenderState<'_>,
) -> Result<String, CoreError> {
    let mut writer = CancelAwareWrite {
        buffer: String::new(),
        bytes_until_check: CHECK_BYTES,
        state,
    };
    format_html_with_plugins(root, options, &mut writer, plugins)
        .map_err(|e| state.format_error(e))?;
    let mut ends = Vec::new();
    if writer.buffer.len() > CLEAN_LIMIT {
        ends = closed_block_ends(&writer.buffer)?;
    }
    ends.push(writer.buffer.len());
    let html = sanitize_blocks(&writer.buffer, &ends, state)?;
    cancellation::check()?;
    Ok(html)
}

/// A lexical boundary must never fall within a raw tag, attribute, comment,
/// script or open ancestor. Malformed or implicitly closed HTML is treated
/// conservatively as one block; Ammonia alone decides which markup survives.
#[derive(Default)]
struct BlockDepth {
    open: RefCell<Vec<LocalName>>,
    closed: Cell<bool>,
}

impl TokenSink for BlockDepth {
    type Handle = ();

    fn process_token(&self, token: Token, _: u64) -> TokenSinkResult<()> {
        use Token::{CommentToken, TagToken};
        let mut stack = self.open.borrow_mut();
        match token {
            TagToken(tag) if tag.kind == EndTag => {
                if stack.last() == Some(&tag.name) {
                    stack.pop();
                }
                self.closed.set(stack.is_empty());
            }
            TagToken(tag) if tag.kind == StartTag => {
                let name: &str = &tag.name;
                if matches!(
                    name,
                    "area"
                        | "base"
                        | "br"
                        | "col"
                        | "embed"
                        | "hr"
                        | "img"
                        | "input"
                        | "link"
                        | "meta"
                        | "param"
                        | "source"
                        | "track"
                        | "wbr"
                ) {
                    self.closed.set(stack.is_empty());
                } else {
                    let mode = match name {
                        "textarea" | "title" => TokenSinkResult::RawData(RawKind::Rcdata),
                        "script" => TokenSinkResult::RawData(RawKind::ScriptData),
                        "iframe" | "noembed" | "noframes" | "style" | "xmp" => {
                            TokenSinkResult::RawData(RawKind::Rawtext)
                        }
                        "plaintext" => TokenSinkResult::Plaintext,
                        _ => TokenSinkResult::Continue,
                    };
                    stack.push(tag.name);
                    return mode;
                }
            }
            CommentToken(_) => self.closed.set(stack.is_empty()),
            _ => {}
        }
        TokenSinkResult::Continue
    }
}

fn closed_block_ends(html: &str) -> Result<Vec<usize>, CoreError> {
    let tokenizer = Tokenizer::new(BlockDepth::default(), Default::default());
    let input = BufferQueue::default();
    let feed = |text: &str| {
        input.push_back(text.into());
        let _ = tokenizer.feed(&input);
    };
    let mut ends = Vec::new();
    let mut start = 0;
    // The end of a raw top-level element need not coincide with a Markdown
    // newline. Feed at most one angle terminator at a time. A '>' inside a
    // quoted attribute or comment cannot emit a closing element token.
    for angle in memchr::memchr_iter(b'>', html.as_bytes()) {
        tokenizer.sink.closed.set(false);
        for chunk in utf8_chunks(&html[start..=angle], CHECK_BYTES) {
            cancellation::check()?;
            feed(chunk);
        }
        start = angle + 1;
        if tokenizer.sink.closed.get() {
            let trailing_newline = usize::from(html.as_bytes().get(start) == Some(&b'\n'));
            ends.push(start + trailing_newline);
        }
    }
    Ok(ends)
}

fn sanitize_blocks(
    rendered: &str,
    ends: &[usize],
    state: &RenderState<'_>,
) -> Result<String, CoreError> {
    let mut result = String::new();
    let mut start = 0;
    let mut previous_end = 0;
    let mut append = |fragment: &str, oversized: bool| -> Result<(), CoreError> {
        cancellation::check()?;
        if oversized {
            result.push_str("<pre>");
            restore_slots(fragment, true, state, &mut result)?;
            result.push_str("</pre>\n");
        } else {
            debug_assert!(fragment.len() <= CLEAN_LIMIT);
            restore_slots(
                &sanitizer().clean(fragment).to_string(),
                false,
                state,
                &mut result,
            )?;
        }
        Ok(())
    };
    for &end in ends {
        if end - start > CLEAN_LIMIT {
            if previous_end > start {
                append(&rendered[start..previous_end], false)?;
            }
            start = previous_end;
            if end - start > CLEAN_LIMIT {
                append(&rendered[start..end], true)?;
                start = end;
            }
        }
        previous_end = end;
    }
    if start < rendered.len() {
        append(&rendered[start..], false)?;
    }
    Ok(result)
}

fn restore_slots(
    mut fragment: &str,
    escape: bool,
    state: &RenderState<'_>,
    result: &mut String,
) -> Result<(), CoreError> {
    let mut append = |text: &str, escape: bool| -> Result<(), CoreError> {
        for chunk in utf8_chunks(text, CHECK_BYTES) {
            cancellation::check()?;
            if escape {
                write_html_escaped(result, chunk).map_err(|e| state.format_error(e))?;
            } else {
                result.push_str(chunk);
            }
        }
        Ok(())
    };
    if let Some(prefix) = state.slot_prefix.get() {
        // Only an entire serialized element can match. Ammonia's serializer
        // escapes angle brackets and quotes in attributes. Slots are single-use
        // and can supply only text already escaped by the code adapter.
        while let Some(start) = fragment.find(prefix) {
            let after = &fragment[start + prefix.len()..];
            let digits = after.bytes().take_while(u8::is_ascii_digit).count();
            let index = after[..digits].parse::<usize>().ok();
            let replacement = after[digits..].strip_prefix("\"></span>").and_then(|rest| {
                let code = state.escaped_code.lock().unwrap().get_mut(index?)?.take()?;
                Some((code, rest))
            });
            if let Some((code, rest)) = replacement {
                append(&fragment[..start], escape)?;
                append(&code, false)?;
                fragment = rest;
            } else {
                append(&fragment[..start + prefix.len()], escape)?;
                fragment = after;
            }
        }
    }
    append(fragment, escape)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::project::markdown::markdown_options;
    use comrak::{parse_document, Arena};

    #[test]
    fn formatter_returns_the_exact_cancellation_or_timeout_from_the_writer() {
        let source = "a".repeat(3 * CHECK_BYTES);
        let arena = Arena::new();
        let options = markdown_options();
        let root = parse_document(&arena, &source, &options);
        let format = || {
            let state = RenderState::new(&source);
            let mut writer = CancelAwareWrite {
                buffer: String::new(),
                bytes_until_check: CHECK_BYTES,
                state: &state,
            };
            let error = format_html_with_plugins(root, &options, &mut writer, &Plugins::default())
                .unwrap_err();
            assert!(writer.buffer.len() < CHECK_BYTES);
            state.format_error(error)
        };
        let operation = "markdown-formatter-cancelled";
        let _scope = cancellation::Scope::begin(Some(operation.into()), None);
        assert!(cancellation::cancel(operation));
        let cancelled = format();
        assert!(matches!(cancelled.code, ErrorCode::Cancelled));
        assert_eq!(cancelled.message, "Operation was cancelled");
        let timed_out = cancellation::with_cleanup_deadline(std::time::Duration::ZERO, format);
        assert!(matches!(timed_out.code, ErrorCode::TimedOut));
        assert_eq!(timed_out.message, "Operation timed out");
    }

    #[test]
    fn sanitizer_splits_only_after_a_closed_html_root() {
        let one = format!("<p>{}</p>\n", "a".repeat(CLEAN_LIMIT / 2));
        let nested = format!(
            "<details>\n\n<p>{}</p>\n\n</details>\n",
            "b".repeat(CLEAN_LIMIT / 2)
        );
        let fake = "<!-- misleading </pre>\n -->\n<img title='fake >\n in attribute'>\n";
        let adjacent = "<p>one</p><p>two</p>";
        let html = format!("{one}{nested}{fake}{adjacent}");
        let ends = closed_block_ends(&html).unwrap();
        assert_eq!(ends[0], one.len());
        assert_eq!(ends[1], one.len() + nested.len());
        assert_eq!(ends.len(), 6);
        let state = RenderState::new(&html);
        let output = sanitize_blocks(&html, &ends, &state).unwrap();
        assert_eq!(output, sanitizer().clean(&html).to_string());
    }

    #[test]
    fn highlight_budget_stays_exhausted_after_first_overflow() {
        let state = RenderState::new("");
        assert!(state.reserve_highlight(HIGHLIGHT_BUDGET - 2));
        assert!(!state.reserve_highlight(3));
        assert!(!state.reserve_highlight(1));
    }
}
