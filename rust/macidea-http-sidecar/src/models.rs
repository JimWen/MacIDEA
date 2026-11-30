use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "command", rename_all = "camelCase")]
pub enum SidecarCommand {
    Version,
    Execute {
        request: ExecuteRequestInput,
    },
    ParseHttpFile {
        content: String,
    },
    ImportPostman {
        json: String,
    },
    ExportPostman {
        collection: PostmanExportInput,
    },
    ImportCurl {
        curl: String,
    },
    ExportCurl {
        request: HttpRequestSpec,
        #[serde(default)]
        variables: BTreeMap<String, String>,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SidecarEnvelope<T: Serialize> {
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub payload: Option<T>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

impl<T: Serialize> SidecarEnvelope<T> {
    pub fn success(payload: T) -> Self {
        Self {
            ok: true,
            payload: Some(payload),
            error: None,
        }
    }

    pub fn failure(message: impl Into<String>) -> SidecarEnvelope<serde_json::Value> {
        SidecarEnvelope {
            ok: false,
            payload: None,
            error: Some(message.into()),
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KeyValueEntry {
    pub key: String,
    pub value: String,
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default)]
    pub is_file: bool,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum AuthSpec {
    #[default]
    None,
    Bearer {
        token: String,
    },
    Basic {
        username: String,
        password: String,
    },
    ApiKey {
        key: String,
        value: String,
        #[serde(default)]
        in_query: bool,
    },
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum BodySpec {
    #[default]
    None,
    Json {
        text: String,
    },
    Raw {
        text: String,
        #[serde(default = "default_plain_content_type")]
        content_type: String,
    },
    FormUrlEncoded {
        fields: Vec<KeyValueEntry>,
    },
    Multipart {
        fields: Vec<KeyValueEntry>,
    },
    Graphql {
        query: String,
        #[serde(default)]
        variables: String,
    },
}

fn default_plain_content_type() -> String {
    "text/plain".to_string()
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AssertionRule {
    pub id: String,
    pub kind: AssertionKind,
    #[serde(default)]
    pub target: String,
    #[serde(default)]
    pub expected: String,
    #[serde(default = "default_true")]
    pub enabled: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AssertionKind {
    StatusEquals,
    Status2xx,
    HeaderContains,
    BodyContains,
    JsonPathExists,
    JsonPathEquals,
    ResponseTimeUnderMs,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExtractionRule {
    pub id: String,
    pub variable_name: String,
    pub source: ExtractionSource,
    pub path: String,
    #[serde(default = "default_true")]
    pub enabled: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ExtractionSource {
    JsonPath,
    Header,
    Status,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HttpRequestSpec {
    #[serde(default)]
    pub name: String,
    #[serde(default = "default_get")]
    pub method: String,
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub query_params: Vec<KeyValueEntry>,
    #[serde(default)]
    pub headers: Vec<KeyValueEntry>,
    #[serde(default)]
    pub auth: AuthSpec,
    #[serde(default)]
    pub body: BodySpec,
    #[serde(default)]
    pub assertions: Vec<AssertionRule>,
    #[serde(default)]
    pub extractions: Vec<ExtractionRule>,
    #[serde(default = "default_timeout_ms")]
    pub timeout_ms: u64,
    #[serde(default = "default_true")]
    pub follow_redirects: bool,
    #[serde(default = "default_true")]
    pub verify_tls: bool,
}

impl Default for HttpRequestSpec {
    fn default() -> Self {
        Self {
            name: String::new(),
            method: default_get(),
            url: String::new(),
            query_params: Vec::new(),
            headers: Vec::new(),
            auth: AuthSpec::None,
            body: BodySpec::None,
            assertions: Vec::new(),
            extractions: Vec::new(),
            timeout_ms: default_timeout_ms(),
            follow_redirects: true,
            verify_tls: true,
        }
    }
}

fn default_get() -> String {
    "GET".to_string()
}

fn default_timeout_ms() -> u64 {
    30_000
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExecuteRequestInput {
    pub request: HttpRequestSpec,
    #[serde(default)]
    pub variables: BTreeMap<String, String>,
    #[serde(default)]
    pub proxy_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CookieEntry {
    pub name: String,
    pub value: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub domain: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TimingBreakdown {
    pub total_ms: u64,
    pub ttfb_ms: u64,
    pub download_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AssertionResult {
    pub rule_id: String,
    pub passed: bool,
    pub actual: String,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExecuteResponseOutput {
    pub status: u16,
    pub status_text: String,
    pub http_version: String,
    pub final_url: String,
    pub headers: Vec<KeyValueEntry>,
    pub cookies: Vec<CookieEntry>,
    pub body: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pretty_body: Option<String>,
    pub content_type: String,
    pub is_binary: bool,
    pub truncated: bool,
    pub size_bytes: usize,
    pub timing: TimingBreakdown,
    pub assertion_results: Vec<AssertionResult>,
    pub extracted_variables: BTreeMap<String, String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ParsedHttpFileOutput {
    pub variables: BTreeMap<String, String>,
    pub requests: Vec<HttpRequestSpec>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PostmanExportInput {
    pub name: String,
    pub requests: Vec<HttpRequestSpec>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ImportedCollectionOutput {
    pub name: String,
    pub variables: BTreeMap<String, String>,
    pub requests: Vec<HttpRequestSpec>,
}
