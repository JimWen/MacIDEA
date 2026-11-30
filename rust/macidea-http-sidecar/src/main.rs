mod executor;
mod formats;
mod models;

use crate::executor::execute_http_request;
use crate::formats::{
    export_curl, export_postman_collection, import_curl, import_postman_collection, parse_http_file,
};
use crate::models::{SidecarCommand, SidecarEnvelope};
use serde_json::json;
use std::io::{self, Read};

const MAX_STDIN_BYTES: usize = 16 * 1024 * 1024;

#[tokio::main]
async fn main() {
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

    match command {
        SidecarCommand::Version => {
            emit_success(json!({
                "name": "macidea-http-sidecar",
                "version": env!("CARGO_PKG_VERSION"),
                "engine": "reqwest"
            }));
        }
        SidecarCommand::Execute { request } => match execute_http_request(request).await {
            Ok(resp) => emit_success(resp),
            Err(err) => {
                emit_failure(err);
                std::process::exit(1);
            }
        },
        SidecarCommand::ParseHttpFile { content } => {
            emit_success(parse_http_file(&content));
        }
        SidecarCommand::ImportPostman { json } => match import_postman_collection(&json) {
            Ok(col) => emit_success(col),
            Err(err) => {
                emit_failure(err);
                std::process::exit(1);
            }
        },
        SidecarCommand::ExportPostman { collection } => {
            match export_postman_collection(&collection) {
                Ok(exported) => emit_success(json!({ "json": exported })),
                Err(err) => {
                    emit_failure(err);
                    std::process::exit(1);
                }
            }
        }
        SidecarCommand::ImportCurl { curl } => match import_curl(&curl) {
            Ok(req) => emit_success(req),
            Err(err) => {
                emit_failure(err);
                std::process::exit(1);
            }
        },
        SidecarCommand::ExportCurl { request, variables } => {
            emit_success(json!({ "command": export_curl(&request, &variables) }));
        }
    }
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
}
