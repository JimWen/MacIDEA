use crate::formats::{evaluate_assertions, extract_variables, interpolate};
use crate::models::{
    AuthSpec, BodySpec, CookieEntry, ExecuteRequestInput, ExecuteResponseOutput, KeyValueEntry,
    TimingBreakdown,
};
use base64::Engine as _;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue, AUTHORIZATION, CONTENT_TYPE};
use reqwest::redirect::Policy;
use reqwest::{Method, Proxy};
use serde_json::{json, Value};
use std::collections::{HashMap, VecDeque};
use std::path::Path;
use std::sync::Mutex;
use std::time::{Duration, Instant};
use url::Url;

const MAX_RESPONSE_BODY_BYTES: usize = 8 * 1024 * 1024;
const MAX_UPLOAD_FILE_BYTES: u64 = 25 * 1024 * 1024;
const MAX_TIMEOUT_MS: u64 = 180_000;
const MAX_CACHED_CLIENTS: usize = 16;

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
struct ClientPoolKey {
    verify_tls: bool,
    follow_redirects: bool,
    proxy_url: Option<String>,
}

/// Bounded connection-pooling cache of `reqwest::Client` instances shared across
/// requests in persistent `--serve` mode.
///
/// Clients intentionally disable a persistent shared cookie jar so cookies from
/// one workspace or request never leak into unrelated subsequent requests.
#[derive(Default)]
pub struct HttpClientPool {
    inner: Mutex<ClientPoolState>,
}

#[derive(Default)]
struct ClientPoolState {
    clients: HashMap<ClientPoolKey, reqwest::Client>,
    order: VecDeque<ClientPoolKey>,
}

impl HttpClientPool {
    pub fn get_or_build(
        &self,
        verify_tls: bool,
        follow_redirects: bool,
        proxy_url: Option<String>,
    ) -> Result<reqwest::Client, String> {
        let key = ClientPoolKey {
            verify_tls,
            follow_redirects,
            proxy_url: proxy_url.clone(),
        };
        if let Ok(guard) = self.inner.lock() {
            if let Some(client) = guard.clients.get(&key) {
                return Ok(client.clone());
            }
        }
        let client = build_http_client(verify_tls, follow_redirects, proxy_url.as_deref(), false)?;
        if let Ok(mut guard) = self.inner.lock() {
            if let Some(existing) = guard.clients.get(&key) {
                return Ok(existing.clone());
            }
            if guard.clients.len() >= MAX_CACHED_CLIENTS {
                if let Some(oldest) = guard.order.pop_front() {
                    guard.clients.remove(&oldest);
                }
            }
            guard.order.push_back(key.clone());
            guard.clients.insert(key, client.clone());
        }
        Ok(client)
    }
}

fn build_http_client(
    verify_tls: bool,
    follow_redirects: bool,
    proxy_url: Option<&str>,
    cookie_store: bool,
) -> Result<reqwest::Client, String> {
    let mut client_builder = reqwest::Client::builder()
        .cookie_store(cookie_store)
        .pool_idle_timeout(Duration::from_secs(30))
        .pool_max_idle_per_host(8)
        .danger_accept_invalid_certs(!verify_tls)
        .redirect(if follow_redirects {
            Policy::limited(10)
        } else {
            Policy::none()
        });

    if let Some(proxy_url) = proxy_url {
        let proxy = Proxy::all(proxy_url).map_err(|e| format!("Invalid proxy URL: {e}"))?;
        client_builder = client_builder.proxy(proxy);
    }

    client_builder
        .build()
        .map_err(|e| format!("Failed to initialize HTTP client: {e}"))
}

#[cfg(test)]
pub async fn execute_http_request(
    input: ExecuteRequestInput,
) -> Result<ExecuteResponseOutput, String> {
    execute_http_request_with_pool(input, None).await
}

pub async fn execute_http_request_with_pool(
    input: ExecuteRequestInput,
    client_pool: Option<&HttpClientPool>,
) -> Result<ExecuteResponseOutput, String> {
    let req = &input.request;
    let vars = &input.variables;

    let raw_url = interpolate(req.url.trim(), vars);
    if raw_url.is_empty() {
        return Err("Request URL is empty".to_string());
    }
    let normalized_url = if raw_url.contains("://") {
        raw_url
    } else {
        format!("https://{raw_url}")
    };
    let mut url =
        Url::parse(&normalized_url).map_err(|e| format!("Invalid URL '{normalized_url}': {e}"))?;

    // Apply enabled query params and query-based API key auth.
    {
        let mut pairs = url.query_pairs_mut();
        for param in req
            .query_params
            .iter()
            .filter(|p| p.enabled && !p.key.trim().is_empty())
        {
            pairs.append_pair(
                &interpolate(param.key.trim(), vars),
                &interpolate(&param.value, vars),
            );
        }
        if let AuthSpec::ApiKey {
            key,
            value,
            in_query: true,
        } = &req.auth
        {
            if !key.trim().is_empty() {
                pairs.append_pair(&interpolate(key.trim(), vars), &interpolate(value, vars));
            }
        }
    }

    let method = Method::from_bytes(req.method.trim().to_uppercase().as_bytes())
        .map_err(|e| format!("Invalid HTTP method '{}': {e}", req.method))?;

    let timeout_ms = req.timeout_ms.clamp(500, MAX_TIMEOUT_MS);
    let resolved_proxy = input
        .proxy_url
        .as_deref()
        .map(|s| interpolate(s.trim(), vars))
        .filter(|s| !s.is_empty());

    let client = if let Some(pool) = client_pool {
        pool.get_or_build(req.verify_tls, req.follow_redirects, resolved_proxy)?
    } else {
        build_http_client(
            req.verify_tls,
            req.follow_redirects,
            resolved_proxy.as_deref(),
            true,
        )?
    };

    let mut header_map = HeaderMap::new();
    for header in req
        .headers
        .iter()
        .filter(|h| h.enabled && !h.key.trim().is_empty())
    {
        let name = HeaderName::from_bytes(interpolate(header.key.trim(), vars).as_bytes())
            .map_err(|e| format!("Invalid header name '{}': {e}", header.key))?;
        let val = HeaderValue::from_str(&interpolate(&header.value, vars))
            .map_err(|e| format!("Invalid header value for '{}': {e}", header.key))?;
        header_map.append(name, val);
    }

    match &req.auth {
        AuthSpec::None => {}
        AuthSpec::Bearer { token } => {
            let resolved = interpolate(token.trim(), vars);
            if !resolved.is_empty() && !header_map.contains_key(AUTHORIZATION) {
                let val = HeaderValue::from_str(&format!("Bearer {resolved}"))
                    .map_err(|e| format!("Invalid Bearer token header: {e}"))?;
                header_map.insert(AUTHORIZATION, val);
            }
        }
        AuthSpec::Basic { username, password } => {
            if !header_map.contains_key(AUTHORIZATION) {
                let creds = format!(
                    "{}:{}",
                    interpolate(username, vars),
                    interpolate(password, vars)
                );
                let encoded = base64::engine::general_purpose::STANDARD.encode(creds.as_bytes());
                let val = HeaderValue::from_str(&format!("Basic {encoded}"))
                    .map_err(|e| format!("Invalid Basic auth header: {e}"))?;
                header_map.insert(AUTHORIZATION, val);
            }
        }
        AuthSpec::ApiKey {
            key,
            value,
            in_query: false,
        } => {
            let resolved_key = interpolate(key.trim(), vars);
            if !resolved_key.is_empty() {
                let name = HeaderName::from_bytes(resolved_key.as_bytes())
                    .map_err(|e| format!("Invalid API key header name: {e}"))?;
                let val = HeaderValue::from_str(&interpolate(value, vars))
                    .map_err(|e| format!("Invalid API key header value: {e}"))?;
                header_map.insert(name, val);
            }
        }
        AuthSpec::ApiKey { in_query: true, .. } => {}
    }

    let mut builder = client
        .request(method, url)
        .timeout(Duration::from_millis(timeout_ms))
        .headers(header_map.clone());

    match &req.body {
        BodySpec::None => {}
        BodySpec::Json { text } => {
            let body_str = interpolate(text, vars);
            if !header_map.contains_key(CONTENT_TYPE) {
                builder = builder.header(CONTENT_TYPE, "application/json");
            }
            builder = builder.body(body_str);
        }
        BodySpec::Raw { text, content_type } => {
            let body_str = interpolate(text, vars);
            if !header_map.contains_key(CONTENT_TYPE) && !content_type.trim().is_empty() {
                builder = builder.header(CONTENT_TYPE, content_type.trim());
            }
            builder = builder.body(body_str);
        }
        BodySpec::FormUrlEncoded { fields } => {
            let pairs: Vec<(String, String)> = fields
                .iter()
                .filter(|f| f.enabled && !f.key.trim().is_empty())
                .map(|f| (interpolate(f.key.trim(), vars), interpolate(&f.value, vars)))
                .collect();
            builder = builder.form(&pairs);
        }
        BodySpec::Multipart { fields } => {
            let mut form = reqwest::multipart::Form::new();
            for field in fields
                .iter()
                .filter(|f| f.enabled && !f.key.trim().is_empty())
            {
                let key = interpolate(field.key.trim(), vars);
                let val = interpolate(&field.value, vars);
                if field.is_file {
                    let path = Path::new(&val);
                    let meta = tokio::fs::metadata(path)
                        .await
                        .map_err(|e| format!("Failed to inspect multipart file '{val}': {e}"))?;
                    if !meta.is_file() {
                        return Err(format!(
                            "Multipart upload path '{val}' is not a regular file"
                        ));
                    }
                    if meta.len() > MAX_UPLOAD_FILE_BYTES {
                        return Err(format!(
                            "Multipart file '{val}' exceeds maximum upload size of {} bytes",
                            MAX_UPLOAD_FILE_BYTES
                        ));
                    }
                    let bytes = tokio::fs::read(path)
                        .await
                        .map_err(|e| format!("Failed to read multipart file '{val}': {e}"))?;
                    let file_name = path
                        .file_name()
                        .and_then(|n| n.to_str())
                        .unwrap_or("upload.bin")
                        .to_string();
                    let part = reqwest::multipart::Part::bytes(bytes).file_name(file_name);
                    form = form.part(key, part);
                } else {
                    form = form.text(key, val);
                }
            }
            builder = builder.multipart(form);
        }
        BodySpec::Graphql { query, variables } => {
            let resolved_query = interpolate(query, vars);
            let resolved_vars = interpolate(variables, vars);
            let vars_json: Value = if resolved_vars.trim().is_empty() {
                json!({})
            } else {
                serde_json::from_str(&resolved_vars)
                    .map_err(|e| format!("Invalid GraphQL variables JSON: {e}"))?
            };
            builder = builder.json(&json!({
                "query": resolved_query,
                "variables": vars_json
            }));
        }
    }

    let started = Instant::now();
    let mut response = builder
        .send()
        .await
        .map_err(|e| format!("HTTP request failed: {e}"))?;
    let ttfb_ms = started.elapsed().as_millis() as u64;

    let status = response.status().as_u16();
    let status_text = response
        .status()
        .canonical_reason()
        .unwrap_or("")
        .to_string();
    let http_version = format!("{:?}", response.version());
    let final_url = response.url().to_string();

    let headers: Vec<KeyValueEntry> = response
        .headers()
        .iter()
        .map(|(k, v)| KeyValueEntry {
            key: k.as_str().to_string(),
            value: v.to_str().unwrap_or("<non-utf8>").to_string(),
            enabled: true,
            is_file: false,
        })
        .collect();

    let cookies: Vec<CookieEntry> = response
        .cookies()
        .map(|c| CookieEntry {
            name: c.name().to_string(),
            value: c.value().to_string(),
            domain: c.domain().map(ToString::to_string),
            path: c.path().map(ToString::to_string),
        })
        .collect();

    let content_type = response
        .headers()
        .get(CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("")
        .to_string();

    // Stream response chunks up to MAX_RESPONSE_BODY_BYTES and stop reading immediately
    // once capped so large or infinite responses cannot stall until timeout.
    let download_start = Instant::now();
    let mut raw_bytes: Vec<u8> = Vec::new();
    let mut total_size: usize = 0;
    let mut truncated = false;
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(|e| format!("Failed reading response body: {e}"))?
    {
        total_size = total_size.saturating_add(chunk.len());
        let remaining = MAX_RESPONSE_BODY_BYTES.saturating_sub(raw_bytes.len());
        let take = remaining.min(chunk.len());
        raw_bytes.extend_from_slice(&chunk[..take]);
        if take < chunk.len() || raw_bytes.len() >= MAX_RESPONSE_BODY_BYTES {
            truncated = true;
            break;
        }
    }
    let download_ms = download_start.elapsed().as_millis() as u64;
    let total_ms = started.elapsed().as_millis() as u64;

    let (body, is_binary) = decode_body_bytes(&raw_bytes, truncated);

    let parsed_json: Option<Value> = if !is_binary {
        serde_json::from_str::<Value>(&body).ok()
    } else {
        None
    };

    let pretty_body = parsed_json
        .as_ref()
        .and_then(|val| serde_json::to_string_pretty(val).ok());

    let assertion_results = evaluate_assertions(
        &req.assertions,
        status,
        &headers,
        &body,
        parsed_json.as_ref(),
        total_ms,
        vars,
    );
    let extracted_variables =
        extract_variables(&req.extractions, status, &headers, parsed_json.as_ref());

    Ok(ExecuteResponseOutput {
        status,
        status_text,
        http_version,
        final_url,
        headers,
        cookies,
        body,
        pretty_body,
        content_type,
        is_binary,
        truncated,
        size_bytes: total_size,
        timing: TimingBreakdown {
            total_ms,
            ttfb_ms,
            download_ms,
        },
        assertion_results,
        extracted_variables,
    })
}

/// Decodes response bytes into UTF-8 text when valid, gracefully trimming an
/// incomplete trailing multi-byte UTF-8 sequence if the stream was truncated at
/// the byte cap so textual responses are not misclassified as binary Base64.
pub(crate) fn decode_body_bytes(raw_bytes: &[u8], truncated: bool) -> (String, bool) {
    match std::str::from_utf8(raw_bytes) {
        Ok(text) => (text.to_string(), false),
        Err(err) => {
            if truncated && err.error_len().is_none() {
                let valid = err.valid_up_to();
                if let Ok(prefix) = std::str::from_utf8(&raw_bytes[..valid]) {
                    return (prefix.to_string(), false);
                }
            }
            (
                base64::engine::general_purpose::STANDARD.encode(raw_bytes),
                true,
            )
        }
    }
}
