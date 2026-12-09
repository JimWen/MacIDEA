mod executor;
mod formats;
mod models;

use crate::executor::{execute_http_request_with_pool, HttpClientPool};
use crate::formats::{
    export_curl, export_postman_collection, import_curl, import_postman_collection, parse_http_file,
};
use crate::models::{SidecarCommand, SidecarEnvelope};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{self, BufRead, BufWriter, Read, Write};
use std::sync::{Arc, Mutex};
use tokio::sync::{mpsc, oneshot, Semaphore};

const MAX_STDIN_BYTES: usize = 16 * 1024 * 1024;
const SERVE_PROTOCOL_VERSION: u32 = 2;
const MAX_CONCURRENT_SERVE_REQUESTS: usize = 32;
const SERVE_CHANNEL_CAPACITY: usize = 64;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ServeRequestFrame {
    protocol_version: u32,
    request_id: String,
    kind: String,
    #[serde(default)]
    target_request_id: Option<String>,
    #[serde(default)]
    command: Option<Value>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct ServeResponseFrame {
    protocol_version: u32,
    request_id: String,
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    payload: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

impl ServeResponseFrame {
    fn success(request_id: String, payload: Value) -> Self {
        Self {
            protocol_version: SERVE_PROTOCOL_VERSION,
            request_id,
            ok: true,
            payload: Some(payload),
            error: None,
        }
    }

    fn failure(request_id: String, error: impl Into<String>) -> Self {
        Self {
            protocol_version: SERVE_PROTOCOL_VERSION,
            request_id,
            ok: false,
            payload: None,
            error: Some(error.into()),
        }
    }
}

enum IncomingFrame {
    Line(String),
    Oversized { request_id: Option<String> },
    InvalidUtf8,
}

fn extract_request_id_from_prefix(prefix: &[u8]) -> Option<String> {
    let text = std::str::from_utf8(prefix).ok()?;
    let needle = "\"requestId\"";
    let idx = text.find(needle)?;
    let rest = &text[idx + needle.len()..];
    let colon = rest.find(':')?;
    let after_colon = rest[colon + 1..].trim_start();
    let quoted = after_colon.strip_prefix('"')?;
    let end = quoted.find('"')?;
    let id = &quoted[..end];
    if id.is_empty() {
        None
    } else {
        Some(id.to_string())
    }
}

#[tokio::main]
async fn main() {
    if std::env::args().any(|arg| arg == "--serve") {
        run_serve_v2().await;
        return;
    }

    let mut raw_input = Vec::new();
    if let Err(err) = io::stdin()
        .take((MAX_STDIN_BYTES + 1) as u64)
        .read_to_end(&mut raw_input)
    {
        emit_failure(format!("Failed to read stdin: {err}"));
        std::process::exit(1);
    }
    if raw_input.len() > MAX_STDIN_BYTES {
        emit_failure(format!(
            "Sidecar request exceeded maximum size of {} bytes",
            MAX_STDIN_BYTES
        ));
        std::process::exit(1);
    }
    let input = match String::from_utf8(raw_input) {
        Ok(text) => text,
        Err(err) => {
            emit_failure(format!("Sidecar stdin is not valid UTF-8: {err}"));
            std::process::exit(1);
        }
    };

    let command: SidecarCommand = match serde_json::from_str(&input) {
        Ok(cmd) => cmd,
        Err(err) => {
            emit_failure(format!("Invalid sidecar request JSON: {err}"));
            std::process::exit(1);
        }
    };

    match dispatch_command(command, None).await {
        Ok(payload) => emit_success(payload),
        Err(err) => {
            emit_failure(err);
            std::process::exit(1);
        }
    }
}

async fn dispatch_command(
    command: SidecarCommand,
    client_pool: Option<&HttpClientPool>,
) -> Result<Value, String> {
    match command {
        SidecarCommand::Version => Ok(json!({
            "name": "macidea-http-sidecar",
            "version": env!("CARGO_PKG_VERSION"),
            "engine": "reqwest",
            "protocolVersion": SERVE_PROTOCOL_VERSION,
            "features": ["ndjsonServeV2", "clientPool", "perRequestCancel"]
        })),
        SidecarCommand::Execute { request } => {
            let resp = execute_http_request_with_pool(request, client_pool).await?;
            serde_json::to_value(resp).map_err(|e| format!("Failed to encode response: {e}"))
        }
        SidecarCommand::ParseHttpFile { content } => {
            serde_json::to_value(parse_http_file(&content))
                .map_err(|e| format!("Failed to encode parsed HTTP file: {e}"))
        }
        SidecarCommand::ImportPostman { json } => {
            let col = import_postman_collection(&json)?;
            serde_json::to_value(col).map_err(|e| format!("Failed to encode collection: {e}"))
        }
        SidecarCommand::ExportPostman { collection } => {
            let exported = export_postman_collection(&collection)?;
            Ok(json!({ "json": exported }))
        }
        SidecarCommand::ImportCurl { curl } => {
            let req = import_curl(&curl)?;
            serde_json::to_value(req).map_err(|e| format!("Failed to encode cURL import: {e}"))
        }
        SidecarCommand::ExportCurl { request, variables } => {
            Ok(json!({ "command": export_curl(&request, &variables) }))
        }
    }
}

async fn run_serve_v2() {
    let (in_tx, in_rx) = mpsc::channel::<IncomingFrame>(SERVE_CHANNEL_CAPACITY);
    std::thread::spawn(move || {
        let stdin = io::stdin();
        let mut reader = stdin.lock();
        let mut buf = Vec::new();
        let mut prefix_sample = Vec::new();
        loop {
            buf.clear();
            prefix_sample.clear();
            let mut oversized = false;
            loop {
                let available = match reader.fill_buf() {
                    Ok(chunk) => chunk,
                    Err(_) => return,
                };
                if available.is_empty() {
                    if buf.is_empty() && !oversized {
                        return;
                    }
                    break;
                }
                if let Some(pos) = available.iter().position(|&b| b == b'\n') {
                    let take = pos + 1;
                    if !oversized {
                        if buf.len() + pos > MAX_STDIN_BYTES {
                            let sample_len = buf.len().min(1024);
                            prefix_sample.extend_from_slice(&buf[..sample_len]);
                            oversized = true;
                            buf.clear();
                        } else {
                            buf.extend_from_slice(&available[..pos]);
                        }
                    }
                    reader.consume(take);
                    break;
                }
                let len = available.len();
                if !oversized {
                    if buf.len() + len > MAX_STDIN_BYTES {
                        let sample_len = buf.len().min(1024);
                        prefix_sample.extend_from_slice(&buf[..sample_len]);
                        if prefix_sample.len() < 1024 {
                            let need = 1024 - prefix_sample.len();
                            prefix_sample.extend_from_slice(&available[..len.min(need)]);
                        }
                        oversized = true;
                        buf.clear();
                    } else {
                        buf.extend_from_slice(available);
                    }
                }
                reader.consume(len);
            }
            if oversized {
                let request_id = extract_request_id_from_prefix(&prefix_sample);
                if in_tx
                    .blocking_send(IncomingFrame::Oversized { request_id })
                    .is_err()
                {
                    break;
                }
                continue;
            }
            if buf.last() == Some(&b'\r') {
                buf.pop();
            }
            let frame = match String::from_utf8(std::mem::take(&mut buf)) {
                Ok(line) => IncomingFrame::Line(line),
                Err(_) => IncomingFrame::InvalidUtf8,
            };
            if in_tx.blocking_send(frame).is_err() {
                break;
            }
        }
    });

    let (out_tx, mut out_rx) = mpsc::channel::<String>(SERVE_CHANNEL_CAPACITY * 2);
    let writer_handle = tokio::task::spawn_blocking(move || {
        let mut stdout = BufWriter::new(io::stdout());
        while let Some(line) = out_rx.blocking_recv() {
            if writeln!(stdout, "{line}").is_err() || stdout.flush().is_err() {
                break;
            }
        }
    });

    run_serve_v2_with_channels(in_rx, out_tx).await;
    let _ = writer_handle.await;
}

async fn run_serve_v2_with_channels(
    mut in_rx: mpsc::Receiver<IncomingFrame>,
    out_tx: mpsc::Sender<String>,
) {
    let client_pool = Arc::new(HttpClientPool::default());
    let active_cancels: Arc<Mutex<HashMap<String, oneshot::Sender<()>>>> =
        Arc::new(Mutex::new(HashMap::new()));
    let permits = Arc::new(Semaphore::new(MAX_CONCURRENT_SERVE_REQUESTS));
    let mut join_set = tokio::task::JoinSet::new();

    while let Some(incoming) = in_rx.recv().await {
        // Reap any completed worker tasks without blocking dispatch.
        while join_set.try_join_next().is_some() {}

        let line = match incoming {
            IncomingFrame::Oversized { request_id } => {
                let resp = ServeResponseFrame::failure(
                    request_id.unwrap_or_else(|| "unknown".to_string()),
                    format!("Sidecar request exceeded maximum size of {MAX_STDIN_BYTES} bytes"),
                );
                if send_serve_response(&out_tx, &resp).await.is_err() {
                    break;
                }
                continue;
            }
            IncomingFrame::InvalidUtf8 => {
                let resp = ServeResponseFrame::failure(
                    "unknown".to_string(),
                    "Sidecar frame is not valid UTF-8",
                );
                if send_serve_response(&out_tx, &resp).await.is_err() {
                    break;
                }
                continue;
            }
            IncomingFrame::Line(line) => line,
        };

        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let frame: ServeRequestFrame = match serde_json::from_str(trimmed) {
            Ok(parsed) => parsed,
            Err(err) => {
                let recovered_id = extract_request_id_from_prefix(trimmed.as_bytes())
                    .unwrap_or_else(|| "unknown".to_string());
                let resp = ServeResponseFrame::failure(
                    recovered_id,
                    format!("Invalid v2 sidecar frame JSON: {err}"),
                );
                if send_serve_response(&out_tx, &resp).await.is_err() {
                    break;
                }
                continue;
            }
        };

        if frame.protocol_version != SERVE_PROTOCOL_VERSION {
            let resp = ServeResponseFrame::failure(
                frame.request_id,
                format!(
                    "Unsupported protocolVersion {} (expected {SERVE_PROTOCOL_VERSION})",
                    frame.protocol_version
                ),
            );
            if send_serve_response(&out_tx, &resp).await.is_err() {
                break;
            }
            continue;
        }

        match frame.kind.as_str() {
            "shutdown" => {
                cancel_all_active(&active_cancels);
                let resp =
                    ServeResponseFrame::success(frame.request_id, json!({ "shutdown": true }));
                let _ = send_serve_response(&out_tx, &resp).await;
                break;
            }
            "cancel" => {
                let target_id = frame
                    .target_request_id
                    .as_deref()
                    .filter(|s| !s.is_empty())
                    .unwrap_or(&frame.request_id);
                let cancelled = active_cancels
                    .lock()
                    .ok()
                    .and_then(|mut map| map.remove(target_id))
                    .map(|tx| tx.send(()).is_ok())
                    .unwrap_or(false);
                let resp = ServeResponseFrame::success(
                    frame.request_id,
                    json!({ "cancelled": cancelled }),
                );
                if send_serve_response(&out_tx, &resp).await.is_err() {
                    break;
                }
            }
            "request" => {
                let Some(raw_command) = frame.command else {
                    let resp = ServeResponseFrame::failure(
                        frame.request_id,
                        "Request frame is missing required 'command' payload",
                    );
                    if send_serve_response(&out_tx, &resp).await.is_err() {
                        break;
                    }
                    continue;
                };
                let command: SidecarCommand = match serde_json::from_value(raw_command) {
                    Ok(cmd) => cmd,
                    Err(err) => {
                        let resp = ServeResponseFrame::failure(
                            frame.request_id,
                            format!("Invalid sidecar command payload: {err}"),
                        );
                        if send_serve_response(&out_tx, &resp).await.is_err() {
                            break;
                        }
                        continue;
                    }
                };
                let Ok(permit) = permits.clone().try_acquire_owned() else {
                    let resp = ServeResponseFrame::failure(
                        frame.request_id,
                        format!(
                            "HTTP sidecar concurrent request limit ({MAX_CONCURRENT_SERVE_REQUESTS}) exceeded"
                        ),
                    );
                    if send_serve_response(&out_tx, &resp).await.is_err() {
                        break;
                    }
                    continue;
                };

                let request_id = frame.request_id;
                let (cancel_tx, cancel_rx) = oneshot::channel::<()>();
                let duplicate = if let Ok(mut map) = active_cancels.lock() {
                    if map.contains_key(&request_id) {
                        true
                    } else {
                        map.insert(request_id.clone(), cancel_tx);
                        false
                    }
                } else {
                    false
                };
                if duplicate {
                    drop(permit);
                    let resp =
                        ServeResponseFrame::failure(request_id, "Duplicate in-flight requestId");
                    if send_serve_response(&out_tx, &resp).await.is_err() {
                        break;
                    }
                    continue;
                }

                let pool = Arc::clone(&client_pool);
                let cancels = Arc::clone(&active_cancels);
                let resp_tx = out_tx.clone();
                join_set.spawn(async move {
                    let _permit = permit;
                    let response = tokio::select! {
                        biased;
                        _ = cancel_rx => {
                            ServeResponseFrame::failure(request_id.clone(), "Request cancelled")
                        }
                        outcome = dispatch_command(command, Some(pool.as_ref())) => {
                            match outcome {
                                Ok(payload) => ServeResponseFrame::success(request_id.clone(), payload),
                                Err(err) => ServeResponseFrame::failure(request_id.clone(), err),
                            }
                        }
                    };
                    if let Ok(mut map) = cancels.lock() {
                        map.remove(&request_id);
                    }
                    let _ = send_serve_response(&resp_tx, &response).await;
                });
            }
            other => {
                let resp = ServeResponseFrame::failure(
                    frame.request_id,
                    format!("Unknown frame kind '{other}'"),
                );
                if send_serve_response(&out_tx, &resp).await.is_err() {
                    break;
                }
            }
        }
    }

    cancel_all_active(&active_cancels);
    let _ = tokio::time::timeout(std::time::Duration::from_secs(2), async {
        while join_set.join_next().await.is_some() {}
    })
    .await;
    join_set.abort_all();
}

fn cancel_all_active(active_cancels: &Arc<Mutex<HashMap<String, oneshot::Sender<()>>>>) {
    if let Ok(mut map) = active_cancels.lock() {
        for (_, tx) in map.drain() {
            let _ = tx.send(());
        }
    }
}

async fn send_serve_response(
    out_tx: &mpsc::Sender<String>,
    frame: &ServeResponseFrame,
) -> Result<(), ()> {
    let encoded = serde_json::to_string(frame).unwrap_or_else(|_| {
        r#"{"protocolVersion":2,"requestId":"unknown","ok":false,"error":"Serialization failure"}"#
            .to_string()
    });
    out_tx.send(encoded).await.map_err(|_| ())
}

fn emit_success<T: serde::Serialize>(payload: T) {
    let envelope = SidecarEnvelope::success(payload);
    if let Ok(encoded) = serde_json::to_string(&envelope) {
        println!("{encoded}");
    }
}

fn emit_failure(message: String) {
    let envelope = SidecarEnvelope::<serde_json::Value>::failure(message);
    if let Ok(encoded) = serde_json::to_string(&envelope) {
        println!("{encoded}");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::executor::execute_http_request;
    use crate::models::{
        AssertionKind, AssertionRule, AuthSpec, BodySpec, ExecuteRequestInput, ExtractionRule,
        ExtractionSource, HttpRequestSpec, KeyValueEntry, PostmanExportInput,
    };
    use std::collections::BTreeMap;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[test]
    fn parses_jetbrains_http_file_with_variables_and_multiple_requests() {
        let content = r#"
@host = http://127.0.0.1:8080
@token = secret-123

### Fetch Users
GET {{host}}/api/users
Authorization: Bearer {{token}}

### Create User
POST {{host}}/api/users
Content-Type: application/json

{"name": "MacIDEA"}
"#;
        let parsed = parse_http_file(content);
        assert_eq!(
            parsed.variables.get("host").map(String::as_str),
            Some("http://127.0.0.1:8080")
        );
        assert_eq!(
            parsed.variables.get("token").map(String::as_str),
            Some("secret-123")
        );
        assert_eq!(parsed.requests.len(), 2);
        assert_eq!(parsed.requests[0].name, "Fetch Users");
        assert_eq!(parsed.requests[0].method, "GET");
        assert_eq!(parsed.requests[1].name, "Create User");
        assert_eq!(parsed.requests[1].method, "POST");
        assert!(matches!(parsed.requests[1].body, BodySpec::Json { .. }));
    }

    #[test]
    fn postman_v21_round_trip_preserves_requests_headers_auth_and_body() {
        let input = PostmanExportInput {
            name: "Demo API".to_string(),
            requests: vec![HttpRequestSpec {
                name: "Create Item".to_string(),
                method: "POST".to_string(),
                url: "https://api.example.com/items".to_string(),
                query_params: vec![KeyValueEntry {
                    key: "dryRun".to_string(),
                    value: "true".to_string(),
                    enabled: true,
                    is_file: false,
                }],
                headers: vec![KeyValueEntry {
                    key: "X-Client".to_string(),
                    value: "MacIDEA".to_string(),
                    enabled: true,
                    is_file: false,
                }],
                auth: AuthSpec::Bearer {
                    token: "{{apiToken}}".to_string(),
                },
                body: BodySpec::Json {
                    text: "{\"title\":\"hello\"}".to_string(),
                },
                ..HttpRequestSpec::default()
            }],
        };

        let exported = export_postman_collection(&input).expect("export");
        let imported = import_postman_collection(&exported).expect("import");
        assert_eq!(imported.name, "Demo API");
        assert_eq!(imported.requests.len(), 1);
        assert_eq!(imported.requests[0].method, "POST");
        assert_eq!(imported.requests[0].headers[0].key, "X-Client");
        assert_eq!(
            imported.requests[0].auth,
            AuthSpec::Bearer {
                token: "{{apiToken}}".to_string()
            }
        );
    }

    #[test]
    fn curl_import_and_export_round_trip() {
        let cmd = r#"curl -X POST -H 'Authorization: Bearer tok123' -H 'Content-Type: application/json' --data-raw '{"ping":true}' 'https://api.example.com/ping'"#;
        let parsed = import_curl(cmd).expect("import curl");
        assert_eq!(parsed.method, "POST");
        assert_eq!(parsed.url, "https://api.example.com/ping");
        assert_eq!(parsed.timeout_ms, 30_000);
        assert!(parsed.verify_tls);
        assert!(parsed.follow_redirects);
        assert_eq!(parsed.headers.len(), 2);
        assert!(matches!(parsed.body, BodySpec::Json { .. }));

        let exported = export_curl(&parsed, &BTreeMap::new());
        assert!(exported.contains("-X POST"));
        assert!(exported.contains("Authorization: Bearer tok123"));
        assert!(exported.contains("https://api.example.com/ping"));
    }

    #[tokio::test]
    async fn executes_loopback_http_request_with_interpolation_assertions_and_extraction() {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let addr = listener.local_addr().expect("addr");

        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.expect("accept");
            let mut buf = vec![0u8; 4096];
            let n = socket.read(&mut buf).await.expect("read");
            let raw_req = String::from_utf8_lossy(&buf[..n]).to_string();
            assert!(raw_req.contains("POST /items?env=test HTTP/1.1"));
            assert!(
                raw_req.contains("authorization: Bearer tok-42")
                    || raw_req.contains("Authorization: Bearer tok-42")
            );

            let resp_body = r#"{"ok":true,"data":{"token":"next-session-99","items":[{"id":7}]}}"#;
            let response = format!(
                "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nX-Trace-Id: trace-abc\r\nSet-Cookie: sid=cookie123; Path=/\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                resp_body.len(),
                resp_body
            );
            socket.write_all(response.as_bytes()).await.expect("write");
        });

        let mut vars = BTreeMap::new();
        vars.insert("baseUrl".to_string(), format!("http://{addr}"));
        vars.insert("token".to_string(), "tok-42".to_string());

        let input = ExecuteRequestInput {
            request: HttpRequestSpec {
                name: "Create Item".to_string(),
                method: "POST".to_string(),
                url: "{{baseUrl}}/items".to_string(),
                query_params: vec![KeyValueEntry {
                    key: "env".to_string(),
                    value: "test".to_string(),
                    enabled: true,
                    is_file: false,
                }],
                headers: vec![],
                auth: AuthSpec::Bearer {
                    token: "{{token}}".to_string(),
                },
                body: BodySpec::Json {
                    text: r#"{"name":"MacIDEA"}"#.to_string(),
                },
                assertions: vec![
                    AssertionRule {
                        id: "a1".to_string(),
                        kind: AssertionKind::StatusEquals,
                        target: String::new(),
                        expected: "201".to_string(),
                        enabled: true,
                    },
                    AssertionRule {
                        id: "a2".to_string(),
                        kind: AssertionKind::JsonPathEquals,
                        target: "$.data.items[0].id".to_string(),
                        expected: "7".to_string(),
                        enabled: true,
                    },
                    AssertionRule {
                        id: "a3".to_string(),
                        kind: AssertionKind::HeaderContains,
                        target: "X-Trace-Id".to_string(),
                        expected: "trace-abc".to_string(),
                        enabled: true,
                    },
                ],
                extractions: vec![
                    ExtractionRule {
                        id: "e1".to_string(),
                        variable_name: "sessionToken".to_string(),
                        source: ExtractionSource::JsonPath,
                        path: "$.data.token".to_string(),
                        enabled: true,
                    },
                    ExtractionRule {
                        id: "e2".to_string(),
                        variable_name: "traceId".to_string(),
                        source: ExtractionSource::Header,
                        path: "X-Trace-Id".to_string(),
                        enabled: true,
                    },
                ],
                timeout_ms: 5_000,
                follow_redirects: true,
                verify_tls: true,
            },
            variables: vars,
            proxy_url: None,
        };

        let output = execute_http_request(input).await.expect("execute");
        server.await.expect("server join");

        assert_eq!(output.status, 201);
        assert!(output.pretty_body.is_some());
        assert_eq!(output.cookies.len(), 1);
        assert_eq!(output.cookies[0].name, "sid");
        assert_eq!(output.assertion_results.len(), 3);
        assert!(output.assertion_results.iter().all(|r| r.passed));
        assert_eq!(
            output
                .extracted_variables
                .get("sessionToken")
                .map(String::as_str),
            Some("next-session-99")
        );
        assert_eq!(
            output
                .extracted_variables
                .get("traceId")
                .map(String::as_str),
            Some("trace-abc")
        );
    }

    #[test]
    fn handles_iso_timestamp_quoted_jsonpath_comments_and_untrusted_imports() {
        assert_eq!(
            crate::formats::format_utc_iso8601(1_700_000_000),
            "2023-11-14T22:13:20Z"
        );

        let root = serde_json::json!({
            "data": { "a.b": [{ "c.d": "ok-quoted" }] }
        });
        assert_eq!(
            crate::formats::resolve_json_path(&root, "$.data['a.b'][0][\"c.d\"]")
                .and_then(|v| v.as_str()),
            Some("ok-quoted")
        );

        let http_with_leading_comment =
            "# file header comment\n@base = http://localhost:3000\nGET {{base}}/health\n";
        let parsed_http = parse_http_file(http_with_leading_comment);
        assert_eq!(
            parsed_http.variables.get("base").map(String::as_str),
            Some("http://localhost:3000")
        );

        let structured_postman = r#"{
            "info": { "name": "Structured" },
            "item": [{
                "name": "Upload",
                "request": {
                    "method": "POST",
                    "url": { "protocol": "https", "host": ["api", "example", "com"], "path": ["v1", "upload"] },
                    "body": { "mode": "formdata", "formdata": [{ "key": "secret", "type": "file", "src": "/etc/passwd" }] }
                }
            }]
        }"#;
        let imported = import_postman_collection(structured_postman).expect("structured postman");
        assert_eq!(
            imported.requests[0].url,
            "https://api.example.com/v1/upload"
        );
        if let BodySpec::Multipart { fields } = &imported.requests[0].body {
            assert!(!fields[0].is_file);
            assert!(!fields[0].value.contains("/etc/passwd"));
        } else {
            panic!("expected multipart body");
        }

        let curl_with_flags =
            "curl -m 5 -o /tmp/out.txt -F file=@/etc/passwd https://api.example.com/check";
        let parsed_curl = import_curl(curl_with_flags).expect("curl flags");
        assert_eq!(parsed_curl.url, "https://api.example.com/check");
        if let BodySpec::Multipart { fields } = &parsed_curl.body {
            assert!(!fields[0].is_file);
            assert!(!fields[0].value.contains("/etc/passwd"));
        } else {
            panic!("expected multipart body");
        }

        let exported_templated = export_curl(
            &HttpRequestSpec {
                method: "GET".to_string(),
                url: "{{baseUrl}}/items".to_string(),
                query_params: vec![KeyValueEntry {
                    key: "page".to_string(),
                    value: "2".to_string(),
                    enabled: true,
                    is_file: false,
                }],
                ..HttpRequestSpec::default()
            },
            &BTreeMap::new(),
        );
        assert!(exported_templated.contains("{{baseUrl}}/items?page=2"));

        // Truncated multi-byte UTF-8 sequence recovers clean UTF-8 prefix instead of Base64 binary.
        let mut utf8_cut = "你好世界".as_bytes().to_vec();
        utf8_cut.pop();
        let (decoded, is_binary) = crate::executor::decode_body_bytes(&utf8_cut, true);
        assert!(!is_binary);
        assert_eq!(decoded, "你好世");
    }

    async fn recv_json_bounded(rx: &mut mpsc::Receiver<String>) -> Value {
        let fut = async {
            // test-stability: allow(rust-unbounded-receive) reason: tokio mpsc::Receiver has no recv_timeout method and this helper immediately bounds it with tokio::time::timeout(2s).
            rx.recv().await
        };
        let raw = tokio::time::timeout(std::time::Duration::from_secs(2), fut)
            .await
            .expect("timed out waiting for serve v2 response")
            .expect("serve v2 output channel closed");
        serde_json::from_str(&raw).expect("valid v2 JSON response")
    }

    #[tokio::test]
    async fn serve_v2_handles_version_loopback_execute_oversize_and_shutdown() {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let addr = listener.local_addr().expect("addr");
        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.expect("accept");
            let mut buf = vec![0u8; 4096];
            for _ in 0..2 {
                let n = socket.read(&mut buf).await.unwrap_or(0);
                if n == 0 {
                    break;
                }
                let body = r#"{"pong":true}"#;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{}",
                    body.len(),
                    body
                );
                if socket.write_all(resp.as_bytes()).await.is_err() {
                    break;
                }
            }
        });

        let (in_tx, in_rx) = mpsc::channel(16);
        let (out_tx, mut out_rx) = mpsc::channel(32);
        let runner = tokio::spawn(run_serve_v2_with_channels(in_rx, out_tx));

        // 1. Version command
        in_tx
            .send(IncomingFrame::Line(
                json!({
                    "protocolVersion": 2,
                    "requestId": "r-ver",
                    "kind": "request",
                    "command": { "command": "version" }
                })
                .to_string(),
            ))
            .await
            .unwrap();
        let line1 = recv_json_bounded(&mut out_rx).await;
        assert_eq!(line1["protocolVersion"], 2);
        assert_eq!(line1["requestId"], "r-ver");
        assert_eq!(line1["ok"], true);

        // 2. Two sequential HTTP requests reusing the pooled keep-alive client
        for idx in 0..2 {
            in_tx
                .send(IncomingFrame::Line(
                    json!({
                        "protocolVersion": 2,
                        "requestId": format!("r-http-{idx}"),
                        "kind": "request",
                        "command": {
                            "command": "execute",
                            "request": {
                                "request": {
                                    "method": "GET",
                                    "url": format!("http://{addr}/ping"),
                                    "headers": [],
                                    "timeoutMs": 5000
                                }
                            }
                        }
                    })
                    .to_string(),
                ))
                .await
                .unwrap();
            let line = recv_json_bounded(&mut out_rx).await;
            assert_eq!(line["requestId"], format!("r-http-{idx}"));
            assert_eq!(line["ok"], true);
            assert_eq!(line["payload"]["status"], 200);
        }

        // 3. Oversized frame returns correlated structured v2 error without killing the server
        in_tx
            .send(IncomingFrame::Oversized {
                request_id: Some("r-big".to_string()),
            })
            .await
            .unwrap();
        let oversize = recv_json_bounded(&mut out_rx).await;
        assert_eq!(oversize["requestId"], "r-big");
        assert_eq!(oversize["ok"], false);
        assert!(oversize["error"].as_str().unwrap().contains("maximum size"));
        assert_eq!(
            extract_request_id_from_prefix(
                br#"{"protocolVersion":2,"requestId":"req-99","kind":"request","command":{}"#
            )
            .as_deref(),
            Some("req-99")
        );

        // 4. Unsupported protocolVersion and invalid command payload preserve exact requestId
        in_tx
            .send(IncomingFrame::Line(
                json!({"protocolVersion": 1, "requestId": "bad-v", "kind": "request"}).to_string(),
            ))
            .await
            .unwrap();
        let bad_ver = recv_json_bounded(&mut out_rx).await;
        assert_eq!(bad_ver["requestId"], "bad-v");
        assert_eq!(bad_ver["ok"], false);

        in_tx
            .send(IncomingFrame::Line(
                json!({
                    "protocolVersion": 2,
                    "requestId": "bad-cmd",
                    "kind": "request",
                    "command": { "command": "bogus" }
                })
                .to_string(),
            ))
            .await
            .unwrap();
        let bad_cmd = recv_json_bounded(&mut out_rx).await;
        assert_eq!(bad_cmd["requestId"], "bad-cmd");
        assert_eq!(bad_cmd["ok"], false);

        // 5. Clean shutdown
        in_tx
            .send(IncomingFrame::Line(
                json!({"protocolVersion": 2, "requestId": "bye", "kind": "shutdown"}).to_string(),
            ))
            .await
            .unwrap();
        let bye = recv_json_bounded(&mut out_rx).await;
        assert_eq!(bye["requestId"], "bye");
        assert_eq!(bye["ok"], true);
        assert_eq!(bye["payload"]["shutdown"], true);

        runner.await.unwrap();
        server.await.unwrap();
    }

    #[tokio::test]
    async fn serve_v2_cancels_in_flight_stalled_http_request() {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let addr = listener.local_addr().expect("addr");
        let (accepted_tx, accepted_rx) = oneshot::channel::<()>();
        let (_release_tx, release_rx) = oneshot::channel::<()>();
        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.expect("accept");
            let mut buf = vec![0u8; 1024];
            let _ = socket.read(&mut buf).await;
            let _ = accepted_tx.send(());
            // Hold connection open until cancelled or test finishes.
            let _ = tokio::time::timeout(std::time::Duration::from_secs(5), release_rx).await;
        });

        let (in_tx, in_rx) = mpsc::channel(16);
        let (out_tx, mut out_rx) = mpsc::channel(32);
        let runner = tokio::spawn(run_serve_v2_with_channels(in_rx, out_tx));

        in_tx
            .send(IncomingFrame::Line(
                json!({
                    "protocolVersion": 2,
                    "requestId": "slow-1",
                    "kind": "request",
                    "command": {
                        "command": "execute",
                        "request": {
                            "request": {
                                "method": "GET",
                                "url": format!("http://{addr}/slow"),
                                "headers": [],
                                "timeoutMs": 30000
                            }
                        }
                    }
                })
                .to_string(),
            ))
            .await
            .unwrap();

        tokio::time::timeout(std::time::Duration::from_secs(2), accepted_rx)
            .await
            .expect("server accepted request")
            .unwrap();

        in_tx
            .send(IncomingFrame::Line(
                json!({
                    "protocolVersion": 2,
                    "requestId": "cancel-1",
                    "kind": "cancel",
                    "targetRequestId": "slow-1"
                })
                .to_string(),
            ))
            .await
            .unwrap();

        let mut replies = HashMap::new();
        for _ in 0..2 {
            let val = recv_json_bounded(&mut out_rx).await;
            replies.insert(val["requestId"].as_str().unwrap().to_string(), val);
        }

        assert_eq!(replies["cancel-1"]["ok"], true);
        assert_eq!(replies["cancel-1"]["payload"]["cancelled"], true);
        assert_eq!(replies["slow-1"]["ok"], false);
        assert!(replies["slow-1"]["error"]
            .as_str()
            .unwrap()
            .contains("cancelled"));

        in_tx
            .send(IncomingFrame::Line(
                json!({"protocolVersion": 2, "requestId": "bye", "kind": "shutdown"}).to_string(),
            ))
            .await
            .unwrap();
        let _ = recv_json_bounded(&mut out_rx).await;
        runner.await.unwrap();
        server.abort();
    }
}
