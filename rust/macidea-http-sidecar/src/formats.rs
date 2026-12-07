use crate::models::{
    AssertionKind, AssertionResult, AssertionRule, AuthSpec, BodySpec, ExtractionRule,
    ExtractionSource, HttpRequestSpec, ImportedCollectionOutput, KeyValueEntry,
    ParsedHttpFileOutput, PostmanExportInput,
};
use regex::Regex;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::sync::OnceLock;
use std::time::{SystemTime, UNIX_EPOCH};

/// Replaces `{{name}}` placeholders using user/environment variables plus
/// Postman-compatible dynamic tokens (`{{$timestamp}}`, `{{$uuid}}`, `{{$randomInt}}`).
pub fn interpolate(input: &str, vars: &BTreeMap<String, String>) -> String {
    static VAR_RE: OnceLock<Regex> = OnceLock::new();
    let re = VAR_RE.get_or_init(|| Regex::new(r"\{\{\s*([^{}\s]+)\s*\}\}").unwrap());
    re.replace_all(input, |caps: &regex::Captures<'_>| {
        let name = &caps[1];
        if let Some(val) = vars.get(name) {
            return val.clone();
        }
        match name {
            "$timestamp" => SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_secs().to_string())
                .unwrap_or_else(|_| "0".to_string()),
            "$isoTimestamp" => {
                let secs = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .map(|d| d.as_secs())
                    .unwrap_or(0);
                format_utc_iso8601(secs)
            }
            "$uuid" => uuid::Uuid::new_v4().to_string(),
            "$randomInt" => {
                let nanos = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .map(|d| d.subsec_nanos())
                    .unwrap_or(42);
                (nanos % 1000).to_string()
            }
            _ => caps[0].to_string(),
        }
    })
    .into_owned()
}

/// Converts Unix epoch seconds into UTC ISO-8601 (`YYYY-MM-DDTHH:MM:SSZ`)
/// using Howard Hinnant's civil-from-days algorithm without extra crates.
pub(crate) fn format_utc_iso8601(epoch_secs: u64) -> String {
    let days = (epoch_secs / 86_400) as i64;
    let secs_of_day = epoch_secs % 86_400;
    let hour = secs_of_day / 3_600;
    let minute = (secs_of_day % 3_600) / 60;
    let second = secs_of_day % 60;

    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = y + if month <= 2 { 1 } else { 0 };
    format!("{year:04}-{month:02}-{day:02}T{hour:02}:{minute:02}:{second:02}Z")
}

/// Evaluates dot, array-index, and quoted-bracket JSONPath expressions such as
/// `$.data.items[0].token` or `$.data['a.b']["c.d"]`.
pub fn resolve_json_path<'a>(root: &'a Value, raw_path: &str) -> Option<&'a Value> {
    let mut s = raw_path.trim();
    if let Some(rest) = s.strip_prefix('$') {
        s = rest;
    }
    if s.is_empty() {
        return Some(root);
    }

    let bytes = s.as_bytes();
    let mut i = 0;
    let mut current = root;
    while i < bytes.len() {
        match bytes[i] {
            b'.' => {
                i += 1;
            }
            b'[' => {
                i += 1;
                if i >= bytes.len() {
                    return None;
                }
                if bytes[i] == b'\'' || bytes[i] == b'"' {
                    let quote = bytes[i];
                    i += 1;
                    let mut key = String::new();
                    let mut closed = false;
                    while i < bytes.len() {
                        if bytes[i] == b'\\' && i + 1 < bytes.len() {
                            key.push(bytes[i + 1] as char);
                            i += 2;
                            continue;
                        }
                        if bytes[i] == quote {
                            i += 1;
                            closed = true;
                            break;
                        }
                        let ch = s[i..].chars().next()?;
                        key.push(ch);
                        i += ch.len_utf8();
                    }
                    if !closed || i >= bytes.len() || bytes[i] != b']' {
                        return None;
                    }
                    i += 1;
                    current = current.get(&key)?;
                } else {
                    let start = i;
                    while i < bytes.len() && bytes[i] != b']' {
                        i += 1;
                    }
                    if i >= bytes.len() {
                        return None;
                    }
                    let index: usize = s[start..i].trim().parse().ok()?;
                    i += 1;
                    current = current.get(index)?;
                }
            }
            _ => {
                let start = i;
                while i < bytes.len() && bytes[i] != b'.' && bytes[i] != b'[' {
                    i += 1;
                }
                let key = &s[start..i];
                if !key.is_empty() {
                    current = current.get(key)?;
                }
            }
        }
    }
    Some(current)
}

pub fn json_value_to_string(value: &Value) -> String {
    match value {
        Value::Null => "null".to_string(),
        Value::Bool(b) => b.to_string(),
        Value::Number(n) => n.to_string(),
        Value::String(s) => s.clone(),
        other => other.to_string(),
    }
}

pub fn evaluate_assertions(
    rules: &[AssertionRule],
    status: u16,
    headers: &[KeyValueEntry],
    body: &str,
    parsed_json: Option<&Value>,
    total_ms: u64,
    vars: &BTreeMap<String, String>,
) -> Vec<AssertionResult> {
    let mut results = Vec::new();
    for rule in rules {
        if !rule.enabled {
            continue;
        }
        let expected = interpolate(&rule.expected, vars);
        let target = interpolate(&rule.target, vars);
        let result = match rule.kind {
            AssertionKind::StatusEquals => {
                let expected_code = expected.trim().parse::<u16>().ok();
                let passed = expected_code == Some(status);
                AssertionResult {
                    rule_id: rule.id.clone(),
                    passed,
                    actual: status.to_string(),
                    message: if passed {
                        format!("Status is {status}")
                    } else {
                        format!("Expected status {expected}, got {status}")
                    },
                }
            }
            AssertionKind::Status2xx => {
                let passed = (200..300).contains(&status);
                AssertionResult {
                    rule_id: rule.id.clone(),
                    passed,
                    actual: status.to_string(),
                    message: if passed {
                        format!("Status {status} is 2xx")
                    } else {
                        format!("Expected 2xx status, got {status}")
                    },
                }
            }
            AssertionKind::HeaderContains => {
                let found = headers
                    .iter()
                    .find(|h| h.key.eq_ignore_ascii_case(&target))
                    .map(|h| h.value.clone());
                let actual = found.clone().unwrap_or_else(|| "<missing>".to_string());
                let passed = found
                    .as_deref()
                    .map(|v| v.to_lowercase().contains(&expected.to_lowercase()))
                    .unwrap_or(false);
                AssertionResult {
                    rule_id: rule.id.clone(),
                    passed,
                    actual,
                    message: if passed {
                        format!("Header '{target}' contains '{expected}'")
                    } else {
                        format!("Header '{target}' does not contain '{expected}'")
                    },
                }
            }
            AssertionKind::BodyContains => {
                let passed = body.contains(&expected);
                AssertionResult {
                    rule_id: rule.id.clone(),
                    passed,
                    actual: format!("{} bytes", body.len()),
                    message: if passed {
                        format!("Body contains '{expected}'")
                    } else {
                        format!("Body does not contain '{expected}'")
                    },
                }
            }
            AssertionKind::JsonPathExists => {
                let resolved = parsed_json.and_then(|v| resolve_json_path(v, &target));
                let passed = resolved.is_some();
                AssertionResult {
                    rule_id: rule.id.clone(),
                    passed,
                    actual: resolved
                        .map(json_value_to_string)
                        .unwrap_or_else(|| "<missing>".to_string()),
                    message: if passed {
                        format!("JSON path '{target}' exists")
                    } else {
                        format!("JSON path '{target}' not found")
                    },
                }
            }
            AssertionKind::JsonPathEquals => {
                let resolved = parsed_json.and_then(|v| resolve_json_path(v, &target));
                let actual = resolved
                    .map(json_value_to_string)
                    .unwrap_or_else(|| "<missing>".to_string());
                let passed = resolved.is_some() && actual == expected;
                AssertionResult {
                    rule_id: rule.id.clone(),
                    passed,
                    actual: actual.clone(),
                    message: if passed {
                        format!("JSON path '{target}' == '{expected}'")
                    } else {
                        format!("Expected '{target}' == '{expected}', got '{actual}'")
                    },
                }
            }
            AssertionKind::ResponseTimeUnderMs => {
                let limit = expected.trim().parse::<u64>().unwrap_or(0);
                let passed = limit > 0 && total_ms < limit;
                AssertionResult {
                    rule_id: rule.id.clone(),
                    passed,
                    actual: format!("{total_ms} ms"),
                    message: if passed {
                        format!("Response time {total_ms} ms < {limit} ms")
                    } else {
                        format!("Response time {total_ms} ms exceeded {limit} ms")
                    },
                }
            }
        };
        results.push(result);
    }
    results
}

pub fn extract_variables(
    rules: &[ExtractionRule],
    status: u16,
    headers: &[KeyValueEntry],
    parsed_json: Option<&Value>,
) -> BTreeMap<String, String> {
    let mut extracted = BTreeMap::new();
    for rule in rules {
        if !rule.enabled || rule.variable_name.trim().is_empty() {
            continue;
        }
        let value = match rule.source {
            ExtractionSource::Status => Some(status.to_string()),
            ExtractionSource::Header => headers
                .iter()
                .find(|h| h.key.eq_ignore_ascii_case(rule.path.trim()))
                .map(|h| h.value.clone()),
            ExtractionSource::JsonPath => parsed_json
                .and_then(|v| resolve_json_path(v, &rule.path))
                .map(json_value_to_string),
        };
        if let Some(val) = value {
            extracted.insert(rule.variable_name.trim().to_string(), val);
        }
    }
    extracted
}

/// Parses JetBrains / VS Code `.http` / `.rest` request files.
pub fn parse_http_file(content: &str) -> ParsedHttpFileOutput {
    let mut variables = BTreeMap::new();
    let mut requests = Vec::new();
    let mut current_blocks: Vec<(String, Vec<&str>)> = Vec::new();
    let mut current_name = String::new();
    let mut current_lines: Vec<&str> = Vec::new();

    for raw_line in content.lines() {
        let line = raw_line.trim_end_matches('\r');
        let trimmed = line.trim();
        if trimmed.starts_with("###") {
            if !current_lines.is_empty() {
                current_blocks.push((current_name.clone(), std::mem::take(&mut current_lines)));
            }
            current_name = trimmed.trim_start_matches('#').trim().to_string();
            continue;
        }
        let has_request_content = current_lines.iter().any(|l| {
            let t = l.trim();
            !t.is_empty() && !t.starts_with('#') && !t.starts_with("//")
        });
        if !has_request_content && trimmed.starts_with('@') {
            if let Some((k, v)) = trimmed[1..].split_once('=') {
                let key = k.trim();
                if !key.is_empty() {
                    variables.insert(key.to_string(), v.trim().to_string());
                }
                continue;
            }
        }
        current_lines.push(line);
    }
    if !current_lines.is_empty() {
        current_blocks.push((current_name, current_lines));
    }

    for (idx, (block_name, lines)) in current_blocks.into_iter().enumerate() {
        if let Some(req) = parse_single_http_block(&block_name, idx + 1, &lines) {
            requests.push(req);
        }
    }

    ParsedHttpFileOutput {
        variables,
        requests,
    }
}

fn parse_single_http_block(name: &str, index: usize, lines: &[&str]) -> Option<HttpRequestSpec> {
    let mut idx = 0;
    while idx < lines.len() {
        let trimmed = lines[idx].trim();
        if trimmed.is_empty() || trimmed.starts_with('#') || trimmed.starts_with("//") {
            idx += 1;
            continue;
        }
        break;
    }
    if idx >= lines.len() {
        return None;
    }

    let request_line = lines[idx].trim();
    idx += 1;
    let parts: Vec<&str> = request_line.split_whitespace().collect();
    if parts.is_empty() {
        return None;
    }
    let known_methods = [
        "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "TRACE",
    ];
    let (method, url) =
        if parts.len() >= 2 && known_methods.contains(&parts[0].to_uppercase().as_str()) {
            (parts[0].to_uppercase(), parts[1].to_string())
        } else if parts[0].starts_with("http://")
            || parts[0].starts_with("https://")
            || parts[0].starts_with("{{")
        {
            ("GET".to_string(), parts[0].to_string())
        } else {
            return None;
        };

    let mut headers = Vec::new();
    while idx < lines.len() {
        let line = lines[idx];
        idx += 1;
        let trimmed = line.trim();
        if trimmed.is_empty() {
            break;
        }
        if trimmed.starts_with('#') || trimmed.starts_with("//") {
            continue;
        }
        if let Some((k, v)) = line.split_once(':') {
            headers.push(KeyValueEntry {
                key: k.trim().to_string(),
                value: v.trim().to_string(),
                enabled: true,
                is_file: false,
            });
        }
    }

    let body_text = if idx < lines.len() {
        lines[idx..].join("\n").trim().to_string()
    } else {
        String::new()
    };

    let content_type = headers
        .iter()
        .find(|h| h.key.eq_ignore_ascii_case("content-type"))
        .map(|h| h.value.to_lowercase())
        .unwrap_or_default();

    let body = if body_text.is_empty() {
        BodySpec::None
    } else if content_type.contains("json")
        || body_text.starts_with('{')
        || body_text.starts_with('[')
    {
        BodySpec::Json { text: body_text }
    } else if content_type.contains("x-www-form-urlencoded") {
        let fields = body_text
            .split('&')
            .filter_map(|pair| {
                let (k, v) = pair.split_once('=')?;
                Some(KeyValueEntry {
                    key: k.to_string(),
                    value: v.to_string(),
                    enabled: true,
                    is_file: false,
                })
            })
            .collect();
        BodySpec::FormUrlEncoded { fields }
    } else {
        BodySpec::Raw {
            text: body_text,
            content_type: if content_type.is_empty() {
                "text/plain".to_string()
            } else {
                content_type
            },
        }
    };

    let resolved_name = if !name.is_empty() {
        name.to_string()
    } else {
        format!("{method} #{index}")
    };

    Some(HttpRequestSpec {
        name: resolved_name,
        method,
        url,
        headers,
        body,
        ..HttpRequestSpec::default()
    })
}

/// Imports a Postman Collection v2.1 JSON document into MacIDEA HTTP Client requests.
pub fn import_postman_collection(raw_json: &str) -> Result<ImportedCollectionOutput, String> {
    let root: Value = serde_json::from_str(raw_json)
        .map_err(|e| format!("Invalid Postman collection JSON: {e}"))?;
    let name = root
        .get("info")
        .and_then(|i| i.get("name"))
        .and_then(Value::as_str)
        .unwrap_or("Imported Collection")
        .to_string();

    let mut variables = BTreeMap::new();
    if let Some(vars) = root.get("variable").and_then(Value::as_array) {
        for var in vars {
            if let (Some(k), Some(v)) = (
                var.get("key").and_then(Value::as_str),
                var.get("value").and_then(Value::as_str),
            ) {
                if !k.is_empty() {
                    variables.insert(k.to_string(), v.to_string());
                }
            }
        }
    }

    let mut requests = Vec::new();
    if let Some(items) = root.get("item").and_then(Value::as_array) {
        collect_postman_items(items, "", &mut requests);
    }

    Ok(ImportedCollectionOutput {
        name,
        variables,
        requests,
    })
}

fn collect_postman_items(items: &[Value], prefix: &str, out: &mut Vec<HttpRequestSpec>) {
    for item in items {
        let item_name = item
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or("Untitled");
        let full_name = if prefix.is_empty() {
            item_name.to_string()
        } else {
            format!("{prefix} / {item_name}")
        };
        if let Some(children) = item.get("item").and_then(Value::as_array) {
            collect_postman_items(children, &full_name, out);
            continue;
        }
        let Some(req) = item.get("request") else {
            continue;
        };
        let method = req
            .get("method")
            .and_then(Value::as_str)
            .unwrap_or("GET")
            .to_uppercase();
        let (url, query_params) = parse_postman_url(req.get("url"));
        let headers = req
            .get("header")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(|h| {
                        let key = h.get("key").and_then(Value::as_str)?.to_string();
                        let value = h
                            .get("value")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .to_string();
                        let disabled = h.get("disabled").and_then(Value::as_bool).unwrap_or(false);
                        Some(KeyValueEntry {
                            key,
                            value,
                            enabled: !disabled,
                            is_file: false,
                        })
                    })
                    .collect()
            })
            .unwrap_or_default();
        let auth = parse_postman_auth(req.get("auth"));
        let body = parse_postman_body(req.get("body"));

        out.push(HttpRequestSpec {
            name: full_name,
            method,
            url,
            query_params,
            headers,
            auth,
            body,
            ..HttpRequestSpec::default()
        });
    }
}

fn parse_postman_url(url_val: Option<&Value>) -> (String, Vec<KeyValueEntry>) {
    match url_val {
        Some(Value::String(s)) => (s.clone(), Vec::new()),
        Some(Value::Object(obj)) => {
            let raw = obj
                .get("raw")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToString::to_string)
                .unwrap_or_else(|| reconstruct_postman_url(obj));
            let base = raw.split('?').next().unwrap_or(&raw).to_string();
            let params: Vec<KeyValueEntry> = obj
                .get("query")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(|q| {
                            let key = q.get("key").and_then(Value::as_str)?.to_string();
                            let value = q
                                .get("value")
                                .and_then(Value::as_str)
                                .unwrap_or("")
                                .to_string();
                            let disabled =
                                q.get("disabled").and_then(Value::as_bool).unwrap_or(false);
                            Some(KeyValueEntry {
                                key,
                                value,
                                enabled: !disabled,
                                is_file: false,
                            })
                        })
                        .collect()
                })
                .unwrap_or_default();
            (if params.is_empty() { raw } else { base }, params)
        }
        _ => (String::new(), Vec::new()),
    }
}

fn reconstruct_postman_url(obj: &serde_json::Map<String, Value>) -> String {
    let protocol = obj
        .get("protocol")
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty());
    let host = match obj.get("host") {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Array(arr)) => arr
            .iter()
            .filter_map(Value::as_str)
            .collect::<Vec<_>>()
            .join("."),
        _ => String::new(),
    };
    let port = obj
        .get("port")
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty());
    let path = match obj.get("path") {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Array(arr)) => arr
            .iter()
            .filter_map(Value::as_str)
            .collect::<Vec<_>>()
            .join("/"),
        _ => String::new(),
    };
    if host.is_empty() && path.is_empty() {
        return String::new();
    }
    let mut out = String::new();
    if let Some(proto) = protocol {
        out.push_str(proto);
        out.push_str("://");
    }
    out.push_str(&host);
    if let Some(p) = port {
        out.push(':');
        out.push_str(p);
    }
    if !path.is_empty() {
        if !out.is_empty() && !out.ends_with('/') && !path.starts_with('/') {
            out.push('/');
        }
        out.push_str(&path);
    }
    out
}

fn parse_postman_auth(auth_val: Option<&Value>) -> AuthSpec {
    let Some(obj) = auth_val.and_then(Value::as_object) else {
        return AuthSpec::None;
    };
    let kind = obj.get("type").and_then(Value::as_str).unwrap_or("noauth");
    let lookup = |arr_name: &str, key: &str| -> String {
        obj.get(arr_name)
            .and_then(Value::as_array)
            .and_then(|arr| {
                arr.iter()
                    .find(|entry| entry.get("key").and_then(Value::as_str) == Some(key))
            })
            .and_then(|entry| entry.get("value").and_then(Value::as_str))
            .unwrap_or("")
            .to_string()
    };
    match kind {
        "bearer" => AuthSpec::Bearer {
            token: lookup("bearer", "token"),
        },
        "basic" => AuthSpec::Basic {
            username: lookup("basic", "username"),
            password: lookup("basic", "password"),
        },
        "apikey" => AuthSpec::ApiKey {
            key: lookup("apikey", "key"),
            value: lookup("apikey", "value"),
            in_query: lookup("apikey", "in") == "query",
        },
        _ => AuthSpec::None,
    }
}

fn parse_postman_body(body_val: Option<&Value>) -> BodySpec {
    let Some(obj) = body_val.and_then(Value::as_object) else {
        return BodySpec::None;
    };
    let mode = obj.get("mode").and_then(Value::as_str).unwrap_or("");
    match mode {
        "raw" => {
            let text = obj
                .get("raw")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            let lang = obj
                .get("options")
                .and_then(|o| o.get("raw"))
                .and_then(|r| r.get("language"))
                .and_then(Value::as_str)
                .unwrap_or("");
            if lang == "json"
                || text.trim_start().starts_with('{')
                || text.trim_start().starts_with('[')
            {
                BodySpec::Json { text }
            } else {
                BodySpec::Raw {
                    text,
                    content_type: "text/plain".to_string(),
                }
            }
        }
        "urlencoded" => {
            let fields = obj
                .get("urlencoded")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(|f| {
                            Some(KeyValueEntry {
                                key: f.get("key").and_then(Value::as_str)?.to_string(),
                                value: f
                                    .get("value")
                                    .and_then(Value::as_str)
                                    .unwrap_or("")
                                    .to_string(),
                                enabled: !f
                                    .get("disabled")
                                    .and_then(Value::as_bool)
                                    .unwrap_or(false),
                                is_file: false,
                            })
                        })
                        .collect()
                })
                .unwrap_or_default();
            BodySpec::FormUrlEncoded { fields }
        }
        "formdata" => {
            let fields = obj
                .get("formdata")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(|f| {
                            let is_file = f.get("type").and_then(Value::as_str) == Some("file");
                            // Never auto-arm arbitrary local file reads from untrusted Postman imports.
                            let value = if is_file {
                                let name = f
                                    .get("src")
                                    .and_then(Value::as_str)
                                    .and_then(|s| std::path::Path::new(s).file_name())
                                    .and_then(|n| n.to_str())
                                    .unwrap_or("file");
                                format!("<select local file: {name}>")
                            } else {
                                f.get("value")
                                    .and_then(Value::as_str)
                                    .unwrap_or("")
                                    .to_string()
                            };
                            Some(KeyValueEntry {
                                key: f.get("key").and_then(Value::as_str)?.to_string(),
                                value,
                                enabled: !f
                                    .get("disabled")
                                    .and_then(Value::as_bool)
                                    .unwrap_or(false),
                                is_file: false,
                            })
                        })
                        .collect()
                })
                .unwrap_or_default();
            BodySpec::Multipart { fields }
        }
        "graphql" => {
            let gql = obj.get("graphql");
            BodySpec::Graphql {
                query: gql
                    .and_then(|g| g.get("query"))
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string(),
                variables: gql
                    .and_then(|g| g.get("variables"))
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string(),
            }
        }
        _ => BodySpec::None,
    }
}

/// Exports a MacIDEA HTTP Client collection to Postman Collection v2.1 JSON.
pub fn export_postman_collection(input: &PostmanExportInput) -> Result<String, String> {
    let items: Vec<Value> = input
        .requests
        .iter()
        .map(|req| {
            let headers: Vec<Value> = req
                .headers
                .iter()
                .map(|h| {
                    json!({
                        "key": h.key,
                        "value": h.value,
                        "disabled": !h.enabled
                    })
                })
                .collect();
            let query: Vec<Value> = req
                .query_params
                .iter()
                .map(|q| {
                    json!({
                        "key": q.key,
                        "value": q.value,
                        "disabled": !q.enabled
                    })
                })
                .collect();
            let body = match &req.body {
                BodySpec::None => Value::Null,
                BodySpec::Json { text } => json!({
                    "mode": "raw",
                    "raw": text,
                    "options": { "raw": { "language": "json" } }
                }),
                BodySpec::Raw { text, .. } => json!({
                    "mode": "raw",
                    "raw": text
                }),
                BodySpec::FormUrlEncoded { fields } => json!({
                    "mode": "urlencoded",
                    "urlencoded": fields.iter().map(|f| json!({
                        "key": f.key, "value": f.value, "disabled": !f.enabled
                    })).collect::<Vec<_>>()
                }),
                BodySpec::Multipart { fields } => json!({
                    "mode": "formdata",
                    "formdata": fields.iter().map(|f| if f.is_file {
                        json!({"key": f.key, "src": f.value, "type": "file", "disabled": !f.enabled})
                    } else {
                        json!({"key": f.key, "value": f.value, "type": "text", "disabled": !f.enabled})
                    }).collect::<Vec<_>>()
                }),
                BodySpec::Graphql { query, variables } => json!({
                    "mode": "graphql",
                    "graphql": { "query": query, "variables": variables }
                }),
            };
            let auth = match &req.auth {
                AuthSpec::None => Value::Null,
                AuthSpec::Bearer { token } => json!({
                    "type": "bearer",
                    "bearer": [{"key": "token", "value": token, "type": "string"}]
                }),
                AuthSpec::Basic { username, password } => json!({
                    "type": "basic",
                    "basic": [
                        {"key": "username", "value": username, "type": "string"},
                        {"key": "password", "value": password, "type": "string"}
                    ]
                }),
                AuthSpec::ApiKey { key, value, in_query } => json!({
                    "type": "apikey",
                    "apikey": [
                        {"key": "key", "value": key, "type": "string"},
                        {"key": "value", "value": value, "type": "string"},
                        {"key": "in", "value": if *in_query { "query" } else { "header" }, "type": "string"}
                    ]
                }),
            };
            let mut request_obj = json!({
                "method": req.method,
                "header": headers,
                "url": {
                    "raw": req.url,
                    "query": query
                }
            });
            if !body.is_null() {
                request_obj["body"] = body;
            }
            if !auth.is_null() {
                request_obj["auth"] = auth;
            }
            json!({
                "name": if req.name.is_empty() { &req.url } else { &req.name },
                "request": request_obj
            })
        })
        .collect();

    let doc = json!({
        "info": {
            "name": input.name,
            "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"
        },
        "item": items
    });
    serde_json::to_string_pretty(&doc).map_err(|e| e.to_string())
}

/// Parses a shell `curl` invocation into an `HttpRequestSpec`.
pub fn import_curl(command: &str) -> Result<HttpRequestSpec, String> {
    let tokens = shell_split(command);
    if tokens.is_empty() {
        return Err("Empty cURL command".to_string());
    }
    let mut method: Option<String> = None;
    let mut url = String::new();
    let mut headers = Vec::new();
    let mut data_parts: Vec<String> = Vec::new();
    let mut form_fields: Vec<KeyValueEntry> = Vec::new();
    let mut auth = AuthSpec::None;
    let mut verify_tls = true;
    let mut follow_redirects = true;

    let mut i = 0;
    if tokens[0].eq_ignore_ascii_case("curl") {
        i = 1;
    }
    while i < tokens.len() {
        let tok = &tokens[i];
        match tok.as_str() {
            "-X" | "--request" => {
                if let Some(m) = tokens.get(i + 1) {
                    method = Some(m.to_uppercase());
                    i += 2;
                    continue;
                }
            }
            "-H" | "--header" => {
                if let Some(h) = tokens.get(i + 1) {
                    if let Some((k, v)) = h.split_once(':') {
                        headers.push(KeyValueEntry {
                            key: k.trim().to_string(),
                            value: v.trim().to_string(),
                            enabled: true,
                            is_file: false,
                        });
                    }
                    i += 2;
                    continue;
                }
            }
            "-d" | "--data" | "--data-raw" | "--data-binary" | "--data-urlencode" => {
                if let Some(d) = tokens.get(i + 1) {
                    data_parts.push(d.clone());
                    i += 2;
                    continue;
                }
            }
            "-F" | "--form" => {
                if let Some(f) = tokens.get(i + 1) {
                    if let Some((k, v)) = f.split_once('=') {
                        let is_file = v.starts_with('@');
                        // Never auto-arm local file reads from imported cURL commands.
                        let value = if is_file {
                            let raw_path = v.trim_start_matches('@');
                            let name = std::path::Path::new(raw_path)
                                .file_name()
                                .and_then(|n| n.to_str())
                                .unwrap_or("file");
                            format!("<select local file: {name}>")
                        } else {
                            v.to_string()
                        };
                        form_fields.push(KeyValueEntry {
                            key: k.to_string(),
                            value,
                            enabled: true,
                            is_file: false,
                        });
                    }
                    i += 2;
                    continue;
                }
            }
            "-u" | "--user" => {
                if let Some(u) = tokens.get(i + 1) {
                    let (user, pass) = u.split_once(':').unwrap_or((u, ""));
                    auth = AuthSpec::Basic {
                        username: user.to_string(),
                        password: pass.to_string(),
                    };
                    i += 2;
                    continue;
                }
            }
            "-A" | "--user-agent" => {
                if let Some(ua) = tokens.get(i + 1) {
                    headers.push(KeyValueEntry {
                        key: "User-Agent".to_string(),
                        value: ua.clone(),
                        enabled: true,
                        is_file: false,
                    });
                    i += 2;
                    continue;
                }
            }
            "-k" | "--insecure" => {
                verify_tls = false;
                i += 1;
                continue;
            }
            "-L" | "--location" => {
                follow_redirects = true;
                i += 1;
                continue;
            }
            "--url" => {
                if let Some(u) = tokens.get(i + 1) {
                    url = u.clone();
                    i += 2;
                    continue;
                }
            }
            "-m" | "--max-time" | "--connect-timeout" | "-o" | "--output" | "-e" | "--referer"
            | "-b" | "--cookie" | "-c" | "--cookie-jar" | "-x" | "--proxy" | "--resolve"
            | "--cacert" | "--cert" | "--key" | "--max-redirs" | "--retry" | "-w"
            | "--write-out" => {
                i += 2;
                continue;
            }
            other if !other.starts_with('-') && url.is_empty() => {
                url = other.to_string();
                i += 1;
                continue;
            }
            _ => {}
        }
        i += 1;
    }

    if url.is_empty() {
        return Err("No URL found in cURL command".to_string());
    }

    let body = if !form_fields.is_empty() {
        BodySpec::Multipart {
            fields: form_fields,
        }
    } else if !data_parts.is_empty() {
        let joined = data_parts.join("&");
        let content_type = headers
            .iter()
            .find(|h| h.key.eq_ignore_ascii_case("content-type"))
            .map(|h| h.value.to_lowercase())
            .unwrap_or_default();
        if content_type.contains("json")
            || joined.trim_start().starts_with('{')
            || joined.trim_start().starts_with('[')
        {
            BodySpec::Json { text: joined }
        } else {
            BodySpec::Raw {
                text: joined,
                content_type: if content_type.is_empty() {
                    "application/x-www-form-urlencoded".to_string()
                } else {
                    content_type
                },
            }
        }
    } else {
        BodySpec::None
    };

    let resolved_method = method.unwrap_or_else(|| {
        if matches!(body, BodySpec::None) {
            "GET".to_string()
        } else {
            "POST".to_string()
        }
    });

    Ok(HttpRequestSpec {
        name: format!("{resolved_method} {url}"),
        method: resolved_method,
        url,
        headers,
        auth,
        body,
        verify_tls,
        follow_redirects,
        ..HttpRequestSpec::default()
    })
}

/// Generates a clean, POSIX-escaped `curl` command for any `HttpRequestSpec`.
pub fn export_curl(request: &HttpRequestSpec, vars: &BTreeMap<String, String>) -> String {
    let mut parts = vec!["curl".to_string()];
    let method = request.method.to_uppercase();
    if method != "GET" {
        parts.push("-X".to_string());
        parts.push(method);
    }
    if !request.verify_tls {
        parts.push("-k".to_string());
    }
    if request.follow_redirects {
        parts.push("-L".to_string());
    }

    let mut target_url = interpolate(&request.url, vars);
    let mut query_pairs: Vec<(String, String)> = request
        .query_params
        .iter()
        .filter(|q| q.enabled && !q.key.is_empty())
        .map(|q| (interpolate(&q.key, vars), interpolate(&q.value, vars)))
        .collect();

    match &request.auth {
        AuthSpec::None => {}
        AuthSpec::Bearer { token } => {
            let t = interpolate(token, vars);
            parts.push("-H".to_string());
            parts.push(shell_quote(&format!("Authorization: Bearer {t}")));
        }
        AuthSpec::Basic { username, password } => {
            let u = interpolate(username, vars);
            let p = interpolate(password, vars);
            parts.push("-u".to_string());
            parts.push(shell_quote(&format!("{u}:{p}")));
        }
        AuthSpec::ApiKey {
            key,
            value,
            in_query,
        } => {
            let k = interpolate(key, vars);
            let v = interpolate(value, vars);
            if *in_query {
                query_pairs.push((k, v));
            } else {
                parts.push("-H".to_string());
                parts.push(shell_quote(&format!("{k}: {v}")));
            }
        }
    }

    for header in request
        .headers
        .iter()
        .filter(|h| h.enabled && !h.key.is_empty())
    {
        let k = interpolate(&header.key, vars);
        let v = interpolate(&header.value, vars);
        parts.push("-H".to_string());
        parts.push(shell_quote(&format!("{k}: {v}")));
    }

    match &request.body {
        BodySpec::None => {}
        BodySpec::Json { text } => {
            if !request
                .headers
                .iter()
                .any(|h| h.enabled && h.key.eq_ignore_ascii_case("content-type"))
            {
                parts.push("-H".to_string());
                parts.push(shell_quote("Content-Type: application/json"));
            }
            parts.push("--data-raw".to_string());
            parts.push(shell_quote(&interpolate(text, vars)));
        }
        BodySpec::Raw { text, content_type } => {
            if !content_type.is_empty()
                && !request
                    .headers
                    .iter()
                    .any(|h| h.enabled && h.key.eq_ignore_ascii_case("content-type"))
            {
                parts.push("-H".to_string());
                parts.push(shell_quote(&format!("Content-Type: {content_type}")));
            }
            parts.push("--data-raw".to_string());
            parts.push(shell_quote(&interpolate(text, vars)));
        }
        BodySpec::FormUrlEncoded { fields } => {
            for field in fields.iter().filter(|f| f.enabled && !f.key.is_empty()) {
                let k = interpolate(&field.key, vars);
                let v = interpolate(&field.value, vars);
                parts.push("--data-urlencode".to_string());
                parts.push(shell_quote(&format!("{k}={v}")));
            }
        }
        BodySpec::Multipart { fields } => {
            for field in fields.iter().filter(|f| f.enabled && !f.key.is_empty()) {
                let k = interpolate(&field.key, vars);
                let v = interpolate(&field.value, vars);
                parts.push("-F".to_string());
                if field.is_file {
                    parts.push(shell_quote(&format!("{k}=@{v}")));
                } else {
                    parts.push(shell_quote(&format!("{k}={v}")));
                }
            }
        }
        BodySpec::Graphql { query, variables } => {
            let vars_val: Value =
                serde_json::from_str(&interpolate(variables, vars)).unwrap_or_else(|_| json!({}));
            let payload = json!({
                "query": interpolate(query, vars),
                "variables": vars_val
            });
            parts.push("-H".to_string());
            parts.push(shell_quote("Content-Type: application/json"));
            parts.push("--data-raw".to_string());
            parts.push(shell_quote(&payload.to_string()));
        }
    }

    if !query_pairs.is_empty() {
        if let Ok(mut parsed) = url::Url::parse(&target_url) {
            {
                let mut pairs = parsed.query_pairs_mut();
                for (k, v) in query_pairs {
                    pairs.append_pair(&k, &v);
                }
            }
            target_url = parsed.to_string();
        } else {
            let encoded = url::form_urlencoded::Serializer::new(String::new())
                .extend_pairs(query_pairs.iter().map(|(k, v)| (k.as_str(), v.as_str())))
                .finish();
            if !encoded.is_empty() {
                let sep = if target_url.contains('?') { '&' } else { '?' };
                target_url.push(sep);
                target_url.push_str(&encoded);
            }
        }
    }
    parts.push(shell_quote(&target_url));
    parts.join(" ")
}

fn shell_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

fn shell_split(input: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    let mut in_single = false;
    let mut in_double = false;
    let mut escaped = false;
    let chars: Vec<char> = input.chars().collect();
    let mut idx = 0;

    while idx < chars.len() {
        let ch = chars[idx];
        idx += 1;
        if escaped {
            if ch != '\n' {
                current.push(ch);
            }
            escaped = false;
            continue;
        }
        if in_single {
            if ch == '\'' {
                in_single = false;
            } else {
                current.push(ch);
            }
            continue;
        }
        if in_double {
            if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                in_double = false;
            } else {
                current.push(ch);
            }
            continue;
        }
        match ch {
            '\\' => escaped = true,
            '\'' => in_single = true,
            '"' => in_double = true,
            c if c.is_whitespace() => {
                if !current.is_empty() {
                    tokens.push(std::mem::take(&mut current));
                }
            }
            other => current.push(other),
        }
    }
    if !current.is_empty() {
        tokens.push(current);
    }
    tokens
}

#[cfg(test)]
mod tests {
    use super::interpolate;
    use std::collections::{BTreeMap, HashSet};
    use uuid::{Uuid, Variant, Version};

    #[test]
    fn interpolate_uuid_generates_unique_rfc4122_v4_uuids() {
        let vars = BTreeMap::new();
        let mut seen = HashSet::new();
        for _ in 0..64 {
            let value = interpolate("{{$uuid}}", &vars);
            let parsed = Uuid::parse_str(&value).expect("interpolated $uuid must parse as UUID");
            assert_eq!(parsed.get_version(), Some(Version::Random));
            assert_eq!(parsed.get_variant(), Variant::RFC4122);
            assert!(seen.insert(parsed), "duplicate UUID v4 generated: {parsed}");
        }
    }
}
