use serde_json::{json, Map, Value};
use sqlparser::{
    ast::{SetExpr, Statement as SqlAstStatement, With},
    dialect::{
        Dialect, GenericDialect, MsSqlDialect, MySqlDialect, PostgreSqlDialect, SQLiteDialect,
    },
    parser::Parser as SqlParser,
};
use std::{
    env,
    fs::{self, OpenOptions},
    io::{self, BufRead, Read, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::atomic::{AtomicU64, Ordering},
    thread,
    time::{Duration, Instant},
};

fn main() {
    let connections = load_json_env("MACIDEA_DB_MCP_CONNECTIONS").unwrap_or_else(|| json!({}));
    let policy = load_json_env("MACIDEA_DB_MCP_POLICY").unwrap_or_else(|| json!({}));
    let audit_path = env::var_os("MACIDEA_DB_MCP_AUDIT_LOG").map(PathBuf::from);
    let recovery_dir = env::var_os("MACIDEA_DB_MCP_RECOVERY_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| env::temp_dir().join("macidea-db-mcp-recovery"));

    let stdin = io::stdin();
    let mut stdout = io::stdout();
    for line in stdin.lock().lines() {
        let line = match line {
            Ok(line) if !line.trim().is_empty() => line,
            _ => continue,
        };
        let request: Value = match serde_json::from_str(&line) {
            Ok(request) => request,
            Err(error) => {
                write_response(
                    &mut stdout,
                    &json!({"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":error.to_string()}}),
                );
                continue;
            }
        };
        if request.get("method").and_then(Value::as_str) == Some("notifications/initialized") {
            continue;
        }
        let response = handle_request(
            &request,
            &connections,
            &policy,
            &recovery_dir,
            audit_path.as_ref(),
        );
        if request.get("id").is_some() {
            write_response(&mut stdout, &response);
        }
    }
}

fn handle_request(
    request: &Value,
    connections: &Value,
    policy: &Value,
    recovery_dir: &PathBuf,
    audit_path: Option<&PathBuf>,
) -> Value {
    let id = request.get("id").cloned().unwrap_or(Value::Null);
    let method = request
        .get("method")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let params = request.get("params").cloned().unwrap_or_else(|| json!({}));
    let result = match method {
        "initialize" => Ok(json!({
            "protocolVersion": "2024-11-05",
            "capabilities": {"tools": {"listChanged": false}},
            "serverInfo": {"name": "macidea-db-mcp", "version": env!("CARGO_PKG_VERSION")}
        })),
        "tools/list" => Ok(tools()),
        "tools/call" => call_tool(&params, connections, policy, recovery_dir, audit_path),
        _ => Err(format!("Unknown MCP method: {method}")),
    };
    match result {
        Ok(value) => json!({"jsonrpc":"2.0","id":id,"result":value}),
        Err(message) => json!({"jsonrpc":"2.0","id":id,"error":{"code":-32000,"message":message}}),
    }
}

fn tools() -> Value {
    let tool = |name: &str, description: &str, properties: Value, required: &[&str]| json!({"name":name,"description":description,"inputSchema":{"type":"object","properties":properties,"required":required}});
    json!({"tools":[
        tool("db_list_connections", "List configured database aliases without revealing credentials.", json!({}), &[]),
        tool("db_list_tables", "List tables, views, or MongoDB collections for a configured connection.", json!({"connection":{"type":"string"}}), &["connection"]),
        tool("db_describe_table", "Read columns, indexes, foreign keys, or sampled MongoDB document fields.", json!({"connection":{"type":"string"},"table":{"type":"string"}}), &["connection","table"]),
        tool("db_list_objects", "List views, routines, triggers, or sequences.", json!({"connection":{"type":"string"},"kind":{"type":"string","enum":["views","routines","triggers","sequences"]}}), &["connection","kind"]),
        tool("db_plan_sql", "Classify SQL and report whether explicit write confirmation is required.", json!({"sql":{"type":"string"}}), &["sql"]),
        tool("db_query", "Execute a bounded read-only SQL query, or a JSON filter against a MongoDB collection.", json!({"connection":{"type":"string"},"table":{"type":"string","description":"Required for MongoDB and interpreted as the collection name."},"sql":{"type":"string","description":"SQL text, or a MongoDB JSON filter object."},"values":{"type":"array"},"limit":{"type":"integer"}}), &["connection","sql"]),
        tool("db_explain", "Inspect the database query plan without executing the query.", json!({"connection":{"type":"string"},"sql":{"type":"string"},"format":{"type":"string"}}), &["connection","sql"]),
        tool("db_diagnostics", "Read table size, locks, slow queries, indexes, data quality, or schema impact diagnostics.", json!({"connection":{"type":"string"},"kind":{"type":"string"},"table":{"type":"string"}}), &["connection","kind"]),
        tool("db_backup", "Create a recoverable SQL backup before an approved change.", json!({"connection":{"type":"string"},"tables":{"type":"array"}}), &["connection"]),
        tool("db_execute", "Execute one approved SQL mutation. Requires policy permission and confirmed=true.", json!({"connection":{"type":"string"},"sql":{"type":"string"},"values":{"type":"array"},"confirmed":{"type":"boolean"}}), &["connection","sql","confirmed"]),
        tool("db_transaction", "Execute multiple statements atomically after policy approval.", json!({"connection":{"type":"string"},"statements":{"type":"array"},"confirmed":{"type":"boolean"}}), &["connection","statements","confirmed"]),
        tool("db_schema_change", "Apply a structured schema change after policy approval.", json!({"connection":{"type":"string"},"operation":{"type":"string"},"table":{"type":"string"},"name":{"type":"string"},"confirmed":{"type":"boolean"}}), &["connection","operation","confirmed"]),
        tool("db_restore", "Restore a previously created backup reference after explicit confirmation.", json!({"connection":{"type":"string"},"reference":{"type":"string"},"confirmed":{"type":"boolean"}}), &["connection","reference","confirmed"])
    ]})
}

fn call_tool(
    params: &Value,
    connections: &Value,
    policy: &Value,
    recovery_dir: &PathBuf,
    audit_path: Option<&PathBuf>,
) -> Result<Value, String> {
    let name = params
        .get("name")
        .and_then(Value::as_str)
        .ok_or("tools/call requires a tool name")?;
    let args = params
        .get("arguments")
        .cloned()
        .unwrap_or_else(|| json!({}));
    let result = match name {
        "db_list_connections" => {
            let rows = connections.as_object().unwrap_or(&Map::new()).iter().map(|(alias, value)| json!({"connection":alias,"kind":value.get("kind").and_then(Value::as_str).unwrap_or("unknown"),"host":value.get("host").and_then(Value::as_str).unwrap_or(""),"database":value.get("database").and_then(Value::as_str).unwrap_or("")})).collect::<Vec<_>>();
            Ok(json!({"rows":rows}))
        }
        "db_plan_sql" => Ok(classify_sql(
            args.get("sql").and_then(Value::as_str).unwrap_or_default(),
        )),
        "db_list_tables" => read_call("listTables", &args, connections, policy, None),
        "db_describe_table" => {
            let table = required_string(&args, "table")?;
            read_call("describeTable", &args, connections, policy, Some(table))
        }
        "db_list_objects" => read_call("listObjects", &args, connections, policy, None),
        "db_query" => read_call(
            "query",
            &args,
            connections,
            policy,
            args.get("table").and_then(Value::as_str),
        ),
        "db_explain" => read_call("explain", &args, connections, policy, None),
        "db_diagnostics" => read_call("diagnostics", &args, connections, policy, None),
        "db_backup" => backup_call(&args, connections, policy, recovery_dir, audit_path),
        "db_execute" => write_call(
            "execute",
            &args,
            connections,
            policy,
            recovery_dir,
            audit_path,
        ),
        "db_transaction" => write_call(
            "transaction",
            &args,
            connections,
            policy,
            recovery_dir,
            audit_path,
        ),
        "db_schema_change" => write_call(
            "schemaChange",
            &args,
            connections,
            policy,
            recovery_dir,
            audit_path,
        ),
        "db_restore" => restore_call(&args, connections, policy, recovery_dir, audit_path),
        _ => Err(format!("Unknown tool: {name}")),
    }?;
    Ok(tool_result(result))
}

fn read_call(
    method: &str,
    args: &Value,
    connections: &Value,
    policy: &Value,
    table: Option<&str>,
) -> Result<Value, String> {
    let alias = required_string(args, "connection")?;
    check_policy(policy, alias, table, "read", false)?;
    let connection = connection_for(connections, alias)?;
    let mut params = args.as_object().cloned().unwrap_or_default();
    params.remove("connection");
    params.insert("connection".into(), connection);
    if method == "listObjects" {
        params
            .entry("objectKind")
            .or_insert_with(|| json!(args.get("kind").and_then(Value::as_str).unwrap_or("views")));
    }
    if method == "diagnostics" {
        params.entry("diagnosticKind").or_insert_with(|| {
            json!(args
                .get("kind")
                .and_then(Value::as_str)
                .unwrap_or("tableSize"))
        });
    }
    let response = sidecar_call(method, Value::Object(params))?;
    unwrap_sidecar(response)
}

fn backup_call(
    args: &Value,
    connections: &Value,
    policy: &Value,
    recovery_dir: &PathBuf,
    audit_path: Option<&PathBuf>,
) -> Result<Value, String> {
    let alias = required_string(args, "connection")?;
    check_policy(policy, alias, None, "backup", true)?;
    let connection = connection_for(connections, alias)?;
    let tables = args.get("tables").cloned().unwrap_or_else(|| json!([]));
    ensure_private_directory(recovery_dir)?;
    let reference = recovery_dir.join(format!("{}.sql", uuid::Uuid::new_v4()));
    let response = sidecar_call(
        "exportSqlToFile",
        json!({"connection":connection,"selectedTables":tables,"includeStructure":true,"includeData":true,"limit":0,"outputPath":reference}),
    )?;
    let result = unwrap_sidecar(response)?;
    let output_path = result
        .get("path")
        .and_then(Value::as_str)
        .ok_or("Sidecar backup did not return an output path")?;
    let ref_metadata = fs::symlink_metadata(&reference).map_err(|error| error.to_string())?;
    if PathBuf::from(output_path) != reference
        || ref_metadata.file_type().is_symlink()
        || !ref_metadata.is_file()
    {
        if !ref_metadata.file_type().is_symlink() && ref_metadata.is_file() {
            let _ = fs::remove_file(&reference);
        }
        return Err("Sidecar backup did not create the requested recovery file".into());
    }
    let bytes = result
        .get("byteCount")
        .and_then(Value::as_u64)
        .ok_or("Sidecar backup did not return a byte count")?;
    if ref_metadata.len() != bytes {
        let _ = fs::remove_file(&reference);
        return Err("Sidecar backup size did not match the created recovery file".into());
    }
    let sha256 = result
        .get("sha256")
        .and_then(Value::as_str)
        .ok_or("Sidecar backup did not return a SHA-256 checksum")?;
    append_audit(
        audit_path,
        json!({"action":"backup","connection":alias,"reference":reference,"bytes":bytes,"sha256":sha256,"succeeded":true}),
    )?;
    Ok(json!({"reference":reference,"bytes":bytes,"sha256":sha256}))
}

fn write_call(
    method: &str,
    args: &Value,
    connections: &Value,
    policy: &Value,
    recovery_dir: &PathBuf,
    audit_path: Option<&PathBuf>,
) -> Result<Value, String> {
    let alias = required_string(args, "connection")?;
    let confirmed = args
        .get("confirmed")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    check_policy(
        policy,
        alias,
        args.get("table").and_then(Value::as_str),
        "write",
        confirmed,
    )?;
    if !confirmed {
        return Err("Write operations require confirmed=true".into());
    }
    let backup = backup_call(
        &json!({"connection":alias}),
        connections,
        policy,
        recovery_dir,
        audit_path,
    )?;
    let connection = connection_for(connections, alias)?;
    let mut params = args.as_object().cloned().unwrap_or_default();
    params.remove("connection");
    params.insert("connection".into(), connection);
    params.insert("allowWrite".into(), json!(true));
    params.insert("confirmed".into(), json!(true));
    if method == "transaction" {
        if let Some(statements) = params.get_mut("statements") {
            normalize_statements(statements);
        }
    }
    let response = sidecar_call(method, Value::Object(params))?;
    let result = unwrap_sidecar(response)?;
    append_audit(
        audit_path,
        json!({"action":method,"connection":alias,"backup":backup,"succeeded":true}),
    )?;
    Ok(result)
}

fn restore_call(
    args: &Value,
    connections: &Value,
    policy: &Value,
    recovery_dir: &PathBuf,
    audit_path: Option<&PathBuf>,
) -> Result<Value, String> {
    let alias = required_string(args, "connection")?;
    let confirmed = args
        .get("confirmed")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    check_policy(policy, alias, None, "write", confirmed)?;
    if !confirmed {
        return Err("Restore requires confirmed=true".into());
    }
    let reference = recovery_reference(recovery_dir, required_string(args, "reference")?)?;
    let backup = backup_call(
        &json!({"connection":alias}),
        connections,
        policy,
        recovery_dir,
        audit_path,
    )?;
    let connection = connection_for(connections, alias)?;
    let response = sidecar_call(
        "restoreSqlFile",
        json!({"connection":connection,"outputPath":reference,"allowWrite":true,"confirmed":true}),
    )?;
    let result = unwrap_sidecar(response)?;
    append_audit(
        audit_path,
        json!({"action":"restore","connection":alias,"reference":reference,"backup":backup,"succeeded":true}),
    )?;
    Ok(result)
}

fn normalize_statements(statements: &mut Value) {
    if let Some(items) = statements.as_array_mut() {
        for item in items {
            if item.get("values").is_none() {
                item.as_object_mut()
                    .map(|object| object.insert("values".into(), json!([])));
            }
        }
    }
}

fn check_policy(
    policy: &Value,
    connection: &str,
    table: Option<&str>,
    action: &str,
    confirmed: bool,
) -> Result<(), String> {
    let default = policy.get("default").and_then(Value::as_object);
    let allowed_default = default
        .and_then(|value| value.get(action))
        .and_then(Value::as_bool)
        .unwrap_or(action == "read" || action == "backup");
    let mut allowed = allowed_default;
    if let Some(connection_policy) = policy
        .get("connections")
        .and_then(|value| value.get(connection))
        .and_then(Value::as_object)
    {
        if let Some(value) = connection_policy.get(action).and_then(Value::as_bool) {
            allowed = value;
        }
        if let Some(table_name) = table {
            if let Some(table_policy) = connection_policy
                .get("tables")
                .and_then(|value| value.get(table_name))
                .and_then(Value::as_object)
            {
                if let Some(value) = table_policy.get(action).and_then(Value::as_bool) {
                    allowed = value;
                }
            }
        }
    }
    if !allowed {
        return Err(format!(
            "Policy denied {action} access for connection {connection}"
        ));
    }
    if action == "write" && !confirmed {
        return Err("Write approval is required".into());
    }
    Ok(())
}

fn parse_sql_ast(sql: &str) -> Option<Vec<SqlAstStatement>> {
    let dialects: Vec<Box<dyn Dialect>> = vec![
        Box::new(GenericDialect {}),
        Box::new(PostgreSqlDialect {}),
        Box::new(MySqlDialect {}),
        Box::new(SQLiteDialect {}),
        Box::new(MsSqlDialect {}),
    ];
    for dialect in dialects {
        if let Ok(statements) = SqlParser::parse_sql(dialect.as_ref(), sql) {
            return Some(statements);
        }
    }
    None
}

fn cte_has_mutation(with: Option<&With>) -> bool {
    let Some(with) = with else {
        return false;
    };
    with.cte_tables.iter().any(|cte| {
        matches!(
            cte.query.body.as_ref(),
            SetExpr::Insert(_) | SetExpr::Update(_) | SetExpr::Delete(_) | SetExpr::Merge(_)
        ) || cte_has_mutation(cte.query.with.as_ref())
    })
}

fn cte_has_dangerous_mutation(with: Option<&With>) -> bool {
    let Some(with) = with else {
        return false;
    };
    with.cte_tables.iter().any(|cte| {
        let body_dangerous = match cte.query.body.as_ref() {
            SetExpr::Update(inner) | SetExpr::Delete(inner) => is_statement_dangerous(inner),
            _ => false,
        };
        body_dangerous || cte_has_dangerous_mutation(cte.query.with.as_ref())
    })
}

fn statement_kind(statement: &SqlAstStatement) -> &'static str {
    match statement {
        SqlAstStatement::Query(query) => {
            if cte_has_mutation(query.with.as_ref())
                || matches!(
                    query.body.as_ref(),
                    SetExpr::Insert(_)
                        | SetExpr::Update(_)
                        | SetExpr::Delete(_)
                        | SetExpr::Merge(_)
                )
            {
                "mutation"
            } else {
                "query"
            }
        }
        SqlAstStatement::Explain { .. }
        | SqlAstStatement::ExplainTable { .. }
        | SqlAstStatement::ShowTables { .. }
        | SqlAstStatement::ShowColumns { .. }
        | SqlAstStatement::ShowDatabases { .. }
        | SqlAstStatement::ShowSchemas { .. }
        | SqlAstStatement::ShowCreate { .. }
        | SqlAstStatement::ShowVariable { .. }
        | SqlAstStatement::ShowVariables { .. }
        | SqlAstStatement::ShowStatus { .. }
        | SqlAstStatement::ShowViews { .. }
        | SqlAstStatement::ShowObjects { .. } => "query",
        SqlAstStatement::Pragma { value, .. } => {
            if value.is_none() {
                "query"
            } else {
                "mutation"
            }
        }
        SqlAstStatement::Insert(_)
        | SqlAstStatement::Update(_)
        | SqlAstStatement::Delete(_)
        | SqlAstStatement::Merge(_) => "mutation",
        SqlAstStatement::CreateTable(_)
        | SqlAstStatement::CreateView(_)
        | SqlAstStatement::CreateIndex(_)
        | SqlAstStatement::CreateSchema { .. }
        | SqlAstStatement::CreateDatabase { .. }
        | SqlAstStatement::CreateFunction(_)
        | SqlAstStatement::CreateTrigger(_)
        | SqlAstStatement::AlterTable(_)
        | SqlAstStatement::AlterIndex { .. }
        | SqlAstStatement::AlterView { .. }
        | SqlAstStatement::Drop { .. }
        | SqlAstStatement::DropFunction { .. }
        | SqlAstStatement::DropProcedure { .. }
        | SqlAstStatement::DropTrigger { .. }
        | SqlAstStatement::Truncate { .. } => "definition",
        _ => "unknown",
    }
}

fn is_statement_dangerous(statement: &SqlAstStatement) -> bool {
    match statement {
        SqlAstStatement::Drop { .. }
        | SqlAstStatement::DropFunction { .. }
        | SqlAstStatement::DropProcedure { .. }
        | SqlAstStatement::DropTrigger { .. }
        | SqlAstStatement::Truncate { .. } => true,
        SqlAstStatement::Update(update) => update.selection.is_none(),
        SqlAstStatement::Delete(delete) => delete.selection.is_none(),
        SqlAstStatement::Query(query) => {
            if cte_has_dangerous_mutation(query.with.as_ref()) {
                return true;
            }
            match query.body.as_ref() {
                SetExpr::Update(inner) | SetExpr::Delete(inner) => is_statement_dangerous(inner),
                _ => false,
            }
        }
        SqlAstStatement::Explain { statement, .. } => is_statement_dangerous(statement),
        _ => false,
    }
}

fn classify_sql(sql: &str) -> Value {
    if let Some(statements) = parse_sql_ast(sql) {
        if !statements.is_empty() {
            let kinds: Vec<&str> = statements.iter().map(statement_kind).collect();
            let kind = if kinds.contains(&"definition") {
                "definition"
            } else if kinds.contains(&"mutation") {
                "mutation"
            } else if kinds.iter().all(|k| *k == "query") {
                "query"
            } else {
                "unknown"
            };
            let dangerous = statements.iter().any(is_statement_dangerous);
            let statement_count = statements.len();
            return json!({
                "kind": kind,
                "requiresConfirmation": dangerous || kind == "unknown",
                "dangerous": dangerous,
                "statementCount": statement_count
            });
        }
    }
    let statement_count = count_sql_statements(sql);
    let trimmed = sql.trim_start();
    let upper = trimmed.to_ascii_uppercase();
    let kind = if upper.starts_with("SELECT")
        || upper.starts_with("SHOW")
        || upper.starts_with("DESCRIBE")
        || upper.starts_with("EXPLAIN")
        || upper.starts_with("PRAGMA")
    {
        "query"
    } else if upper.starts_with("INSERT")
        || upper.starts_with("UPDATE")
        || upper.starts_with("DELETE")
        || upper.starts_with("MERGE")
        || upper.starts_with("REPLACE")
    {
        "mutation"
    } else if upper.starts_with("CREATE")
        || upper.starts_with("ALTER")
        || upper.starts_with("DROP")
        || upper.starts_with("TRUNCATE")
    {
        "definition"
    } else {
        "unknown"
    };
    let has_where = upper.split_whitespace().any(|token| token == "WHERE");
    let dangerous = upper.starts_with("DROP ")
        || upper.starts_with("TRUNCATE ")
        || (upper.starts_with("UPDATE ") && !has_where)
        || (upper.starts_with("DELETE ") && !has_where);
    json!({"kind":kind,"requiresConfirmation":dangerous || kind == "unknown","dangerous":dangerous,"statementCount":statement_count})
}

fn dollar_quote_tag_len(chars: &[char], start: usize) -> Option<usize> {
    if start >= chars.len() || chars[start] != '$' {
        return None;
    }
    let mut i = start + 1;
    while i < chars.len() {
        let ch = chars[i];
        if ch == '$' {
            return Some(i + 1 - start);
        }
        if !(ch.is_ascii_alphanumeric() || ch == '_') {
            return None;
        }
        i += 1;
    }
    None
}

fn count_sql_statements(sql: &str) -> usize {
    let mut count = 0;
    let mut has_content = false;
    let mut quote = None;
    let mut line_comment = false;
    let mut block_comment_depth: usize = 0;
    let characters: Vec<char> = sql.chars().collect();
    let mut index = 0;

    while index < characters.len() {
        let character = characters[index];
        let next = characters.get(index + 1).copied();
        if line_comment {
            if character == '\n' {
                line_comment = false;
            }
            index += 1;
            continue;
        }
        if block_comment_depth > 0 {
            if character == '/' && next == Some('*') {
                block_comment_depth += 1;
                index += 2;
            } else if character == '*' && next == Some('/') {
                block_comment_depth -= 1;
                index += 2;
            } else {
                index += 1;
            }
            continue;
        }
        if let Some(active_quote) = quote {
            if character == active_quote {
                if next == Some(active_quote) {
                    index += 2;
                    continue;
                }
                quote = None;
            }
            has_content = true;
            index += 1;
            continue;
        }
        if character == '-' && next == Some('-') {
            line_comment = true;
            index += 2;
            continue;
        }
        if character == '/' && next == Some('*') {
            block_comment_depth = 1;
            index += 2;
            continue;
        }
        if character == '$' {
            if let Some(tag_len) = dollar_quote_tag_len(&characters, index) {
                let tag = &characters[index..index + tag_len];
                has_content = true;
                index += tag_len;
                while index + tag_len <= characters.len() {
                    if &characters[index..index + tag_len] == tag {
                        index += tag_len;
                        break;
                    }
                    index += 1;
                }
                continue;
            }
        }
        if matches!(character, '\'' | '"' | '`') {
            quote = Some(character);
            has_content = true;
            index += 1;
            continue;
        }
        if character == ';' {
            if has_content {
                count += 1;
                has_content = false;
            }
        } else if !character.is_whitespace() {
            has_content = true;
        }
        index += 1;
    }
    if has_content {
        count += 1;
    }
    count
}

fn connection_for(connections: &Value, alias: &str) -> Result<Value, String> {
    connections
        .get(alias)
        .cloned()
        .ok_or_else(|| format!("Unknown database connection alias: {alias}"))
}

fn recovery_reference(recovery_dir: &PathBuf, requested: &str) -> Result<PathBuf, String> {
    let root = fs::canonicalize(recovery_dir).map_err(|error| error.to_string())?;
    let reference = fs::canonicalize(requested).map_err(|error| error.to_string())?;
    if !reference.starts_with(&root) {
        return Err("Restore reference is outside the configured recovery directory".into());
    }
    Ok(reference)
}

fn required_string<'a>(value: &'a Value, key: &str) -> Result<&'a str, String> {
    value
        .get(key)
        .and_then(Value::as_str)
        .filter(|value| !value.is_empty())
        .ok_or_else(|| format!("Missing required argument: {key}"))
}

const DEFAULT_SIDECAR_TIMEOUT_MS: u64 = 60_000;
const MAX_SIDECAR_STDOUT_BYTES: usize = 32 * 1024 * 1024;
const MAX_SIDECAR_STDERR_BYTES: usize = 1024 * 1024;

fn read_bounded<R: Read>(mut reader: R, limit: usize) -> Result<(Vec<u8>, bool), String> {
    let mut buf = Vec::new();
    let mut chunk = [0u8; 8192];
    let mut truncated = false;
    loop {
        let read = reader.read(&mut chunk).map_err(|error| error.to_string())?;
        if read == 0 {
            break;
        }
        let remaining = limit.saturating_sub(buf.len());
        if remaining > 0 {
            buf.extend_from_slice(&chunk[..read.min(remaining)]);
        }
        if read > remaining {
            truncated = true;
        }
    }
    Ok((buf, truncated))
}

fn kill_process_tree(child: &mut std::process::Child) {
    #[cfg(unix)]
    {
        let pid = child.id() as libc::pid_t;
        if pid > 0 {
            // Send SIGKILL to the entire child process group so nested helpers
            // (such as ssh tunnels or shell grandchildren) release pipes immediately.
            unsafe {
                libc::kill(-pid, libc::SIGKILL);
            }
        }
    }
    let _ = child.kill();
    let _ = child.wait();
}

fn run_sidecar_command(
    executable: &PathBuf,
    request_payload: &[u8],
    timeout: Duration,
) -> Result<(std::process::ExitStatus, Vec<u8>, Vec<u8>, bool), String> {
    let mut command = Command::new(executable);
    command
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        command.process_group(0);
    }
    let mut child = command.spawn().map_err(|error| error.to_string())?;
    let mut stdin = child.stdin.take().ok_or("Could not open sidecar stdin")?;
    let stdout = child.stdout.take().ok_or("Could not open sidecar stdout")?;
    let stderr = child.stderr.take().ok_or("Could not open sidecar stderr")?;

    let stdout_handle = thread::spawn(move || read_bounded(stdout, MAX_SIDECAR_STDOUT_BYTES));
    let stderr_handle = thread::spawn(move || read_bounded(stderr, MAX_SIDECAR_STDERR_BYTES));

    // Start the bounded deadline BEFORE writing request_payload so a stalled sidecar
    // that never drains stdin cannot block indefinitely on a full OS pipe buffer.
    let deadline = Instant::now() + timeout;
    let payload_owned = request_payload.to_vec();
    let writer_handle = thread::spawn(move || {
        let result = stdin.write_all(&payload_owned);
        drop(stdin);
        result
    });

    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) => {
                if Instant::now() >= deadline {
                    kill_process_tree(&mut child);
                    let _ = writer_handle.join();
                    let _ = stdout_handle.join();
                    let _ = stderr_handle.join();
                    return Err(format!(
                        "Database sidecar timed out after {} ms",
                        timeout.as_millis()
                    ));
                }
                thread::sleep(Duration::from_millis(10));
            }
            Err(error) => {
                kill_process_tree(&mut child);
                let _ = writer_handle.join();
                let _ = stdout_handle.join();
                let _ = stderr_handle.join();
                return Err(error.to_string());
            }
        }
    };

    let write_outcome = writer_handle
        .join()
        .map_err(|_| "Sidecar stdin writer panicked".to_string())?;
    let (stdout_bytes, stdout_truncated) = stdout_handle
        .join()
        .map_err(|_| "Sidecar stdout reader panicked".to_string())??;
    let (stderr_bytes, _) = stderr_handle
        .join()
        .map_err(|_| "Sidecar stderr reader panicked".to_string())??;
    if let Err(error) = write_outcome {
        if status.success() && stdout_bytes.is_empty() {
            return Err(error.to_string());
        }
    }
    Ok((status, stdout_bytes, stderr_bytes, stdout_truncated))
}

fn sidecar_call(method: &str, params: Value) -> Result<Value, String> {
    let sidecar = env::var_os("MACIDEA_DB_SIDECAR_EXECUTABLE")
        .map(PathBuf::from)
        .or_else(|| {
            env::current_exe().ok().and_then(|path| {
                path.parent()
                    .map(|parent| parent.join("macidea-db-sidecar"))
            })
        })
        .ok_or("Database sidecar executable was not found")?;
    let timeout_ms = env::var("MACIDEA_DB_MCP_TIMEOUT_MS")
        .ok()
        .and_then(|raw| raw.parse::<u64>().ok())
        .filter(|value| *value > 0)
        .unwrap_or(DEFAULT_SIDECAR_TIMEOUT_MS);
    let request = json!({"id":uuid::Uuid::new_v4().to_string(),"method":method,"params":params});
    let (status, stdout, stderr, stdout_truncated) = run_sidecar_command(
        &sidecar,
        request.to_string().as_bytes(),
        Duration::from_millis(timeout_ms),
    )?;
    if stdout_truncated {
        return Err("Database sidecar response exceeded maximum output limit (32 MiB)".into());
    }
    let response: Value = serde_json::from_slice(&stdout).map_err(|error| {
        let stderr_text = String::from_utf8_lossy(&stderr);
        if stderr_text.trim().is_empty() {
            format!("Invalid sidecar response: {error}")
        } else {
            format!("Invalid sidecar response: {error} ({})", stderr_text.trim())
        }
    })?;
    if !status.success() {
        return Err(response
            .get("error")
            .and_then(|error| error.get("message"))
            .and_then(Value::as_str)
            .unwrap_or("Sidecar failed")
            .into());
    }
    Ok(response)
}

fn unwrap_sidecar(response: Value) -> Result<Value, String> {
    if response.get("ok").and_then(Value::as_bool) != Some(true) {
        return Err(response
            .get("error")
            .and_then(|error| error.get("message"))
            .and_then(Value::as_str)
            .unwrap_or("Sidecar request failed")
            .into());
    }
    response
        .get("result")
        .cloned()
        .ok_or_else(|| "Sidecar returned no result".into())
}

fn tool_result(value: Value) -> Value {
    json!({"content":[{"type":"text","text":serde_json::to_string_pretty(&value).unwrap_or_else(|_| value.to_string())}]})
}

static NEXT_AUDIT_TEMP_SEQ: AtomicU64 = AtomicU64::new(1);
const MAX_AUDIT_LOG_BYTES: u64 = 4 * 1024 * 1024;

struct TempFileCleanupGuard {
    path: PathBuf,
    active: bool,
}

impl TempFileCleanupGuard {
    fn new(path: PathBuf) -> Self {
        Self { path, active: true }
    }

    fn disarm(&mut self) {
        self.active = false;
    }
}

impl Drop for TempFileCleanupGuard {
    fn drop(&mut self) {
        if self.active {
            let _ = fs::remove_file(&self.path);
        }
    }
}

fn is_macos_system_root_symlink(path: &Path, metadata: &fs::Metadata) -> bool {
    #[cfg(target_os = "macos")]
    {
        use std::os::unix::fs::MetadataExt;
        metadata.uid() == 0 && matches!(path.to_str(), Some("/tmp" | "/var" | "/etc"))
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (path, metadata);
        false
    }
}

fn reject_symlinked_ancestors(dir: &Path) -> Result<(), String> {
    let mut prefix = PathBuf::new();
    for component in dir.components() {
        prefix.push(component);
        if prefix.as_os_str().is_empty() || prefix == Path::new("/") {
            continue;
        }
        match fs::symlink_metadata(&prefix) {
            Ok(metadata) => {
                if metadata.file_type().is_symlink() {
                    if !is_macos_system_root_symlink(&prefix, &metadata) {
                        return Err(format!(
                            "Refusing to traverse symlinked directory: {}",
                            prefix.display()
                        ));
                    }
                } else if !metadata.is_dir() {
                    return Err(format!(
                        "Ancestor path is not a directory: {}",
                        prefix.display()
                    ));
                }
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => break,
            Err(error) => return Err(error.to_string()),
        }
    }
    Ok(())
}

fn ensure_private_directory(dir: &Path) -> Result<(), String> {
    if dir.as_os_str().is_empty() {
        return Ok(());
    }
    reject_symlinked_ancestors(dir)?;
    if let Ok(metadata) = fs::symlink_metadata(dir) {
        if metadata.file_type().is_symlink() {
            return Err(format!(
                "Refusing to use symlinked directory: {}",
                dir.display()
            ));
        }
        if !metadata.is_dir() {
            return Err(format!(
                "Path exists and is not a directory: {}",
                dir.display()
            ));
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::{MetadataExt, PermissionsExt};
            let current_uid = unsafe { libc::geteuid() };
            if metadata.uid() == current_uid && (metadata.permissions().mode() & 0o077) != 0 {
                fs::set_permissions(dir, fs::Permissions::from_mode(0o700))
                    .map_err(|error| error.to_string())?;
            }
        }
        return Ok(());
    }
    let mut missing = Vec::new();
    let mut cursor = dir;
    while !cursor.as_os_str().is_empty() {
        match fs::symlink_metadata(cursor) {
            Ok(metadata) => {
                if metadata.file_type().is_symlink() {
                    if !is_macos_system_root_symlink(cursor, &metadata) {
                        return Err(format!(
                            "Refusing to create private directory beneath symlink: {}",
                            cursor.display()
                        ));
                    }
                } else if !metadata.is_dir() {
                    return Err(format!(
                        "Ancestor path is not a directory: {}",
                        cursor.display()
                    ));
                }
                break;
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                missing.push(cursor.to_path_buf());
                match cursor.parent() {
                    Some(parent) if parent != cursor => cursor = parent,
                    _ => break,
                }
            }
            Err(error) => return Err(error.to_string()),
        }
    }
    for component in missing.into_iter().rev() {
        let mut builder = fs::DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        match builder.create(&component) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error.to_string()),
        }
    }
    Ok(())
}

fn create_private_temp_file(parent: &Path) -> io::Result<(fs::File, PathBuf)> {
    let pid = std::process::id();
    for _ in 0..64 {
        let seq = NEXT_AUDIT_TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let candidate = parent.join(format!(".macidea-audit-{pid}-{seq}.tmp"));
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600).custom_flags(libc::O_NOFOLLOW);
        }
        match options.open(&candidate) {
            Ok(file) => return Ok((file, candidate)),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(error),
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "Could not allocate unique temporary audit file",
    ))
}

fn rotated_audit_path(path: &Path) -> Result<PathBuf, String> {
    let file_name = path
        .file_name()
        .ok_or_else(|| "Audit log path must include a file name".to_string())?;
    let mut rotated_name = file_name.to_os_string();
    rotated_name.push(".1");
    Ok(path.with_file_name(rotated_name))
}

fn create_private_audit_file_atomically<F>(path: &Path, write_fn: F) -> Result<(), String>
where
    F: FnOnce(&mut fs::File) -> io::Result<()>,
{
    let parent = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    let (mut temp_file, temp_path) =
        create_private_temp_file(parent).map_err(|error| error.to_string())?;
    let mut guard = TempFileCleanupGuard::new(temp_path.clone());

    write_fn(&mut temp_file).map_err(|error| error.to_string())?;
    temp_file.flush().map_err(|error| error.to_string())?;
    temp_file.sync_all().map_err(|error| error.to_string())?;
    drop(temp_file);

    if let Ok(metadata) = fs::symlink_metadata(path) {
        if metadata.file_type().is_symlink() {
            return Err(format!(
                "Refusing to replace symlink audit log: {}",
                path.display()
            ));
        }
    }
    fs::rename(&temp_path, path).map_err(|error| error.to_string())?;
    guard.disarm();
    Ok(())
}

fn append_audit(path: Option<&PathBuf>, value: Value) -> Result<(), String> {
    let Some(path) = path else {
        return Ok(());
    };
    append_audit_bounded(path, &value, MAX_AUDIT_LOG_BYTES)
}

fn append_audit_bounded(path: &Path, value: &Value, max_bytes: u64) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            ensure_private_directory(parent)?;
        }
    }
    let line = format!("{value}\n");
    let line_len = line.len() as u64;
    if line_len > max_bytes {
        return Err(format!(
            "Audit record size ({line_len} bytes) exceeds maximum audit log size ({max_bytes} bytes)"
        ));
    }
    match fs::symlink_metadata(path) {
        Ok(metadata) => {
            if metadata.file_type().is_symlink() {
                return Err(format!(
                    "Refusing to write audit log through symlink: {}",
                    path.display()
                ));
            }
            if !metadata.is_file() {
                return Err(format!(
                    "Audit log target is not a regular file: {}",
                    path.display()
                ));
            }
            // Rotate boundedly before appending a record that would push the active
            // log past `max_bytes` so appends stay O(1) and strictly bounded.
            if metadata.len() > 0 && metadata.len().saturating_add(line_len) > max_bytes {
                // Tighten permissions on the existing log before exposing it as `.1`
                // so a pre-existing permissive audit file never remains world-readable.
                #[cfg(unix)]
                {
                    use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
                    let mut harden_opts = OpenOptions::new();
                    harden_opts.read(true).custom_flags(libc::O_NOFOLLOW);
                    let existing_file =
                        harden_opts.open(path).map_err(|error| error.to_string())?;
                    let fd_meta = existing_file
                        .metadata()
                        .map_err(|error| error.to_string())?;
                    if !fd_meta.is_file() {
                        return Err(format!(
                            "Audit log target is not a regular file: {}",
                            path.display()
                        ));
                    }
                    let current_uid = unsafe { libc::geteuid() };
                    if fd_meta.uid() == current_uid && (fd_meta.permissions().mode() & 0o077) != 0 {
                        existing_file
                            .set_permissions(fs::Permissions::from_mode(0o600))
                            .map_err(|error| error.to_string())?;
                    }
                }
                let rotated = rotated_audit_path(path)?;
                if let Ok(rot_meta) = fs::symlink_metadata(&rotated) {
                    if rot_meta.file_type().is_symlink() || !rot_meta.is_file() {
                        return Err(format!(
                            "Refusing to rotate audit log over non-regular path: {}",
                            rotated.display()
                        ));
                    }
                }
                fs::rename(path, &rotated).map_err(|error| error.to_string())?;
                return create_private_audit_file_atomically(path, |file| {
                    file.write_all(line.as_bytes())
                });
            }

            let mut append_opts = OpenOptions::new();
            append_opts.append(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                append_opts.custom_flags(libc::O_NOFOLLOW);
            }
            let mut file = append_opts.open(path).map_err(|error| error.to_string())?;
            let fd_meta = file.metadata().map_err(|error| error.to_string())?;
            if !fd_meta.is_file() {
                return Err(format!(
                    "Audit log descriptor is not a regular file: {}",
                    path.display()
                ));
            }
            #[cfg(unix)]
            {
                use std::os::unix::fs::{MetadataExt, PermissionsExt};
                let current_uid = unsafe { libc::geteuid() };
                if fd_meta.uid() == current_uid && (fd_meta.permissions().mode() & 0o077) != 0 {
                    file.set_permissions(fs::Permissions::from_mode(0o600))
                        .map_err(|error| error.to_string())?;
                }
            }
            file.write_all(line.as_bytes())
                .map_err(|error| error.to_string())?;
            file.flush().map_err(|error| error.to_string())
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            create_private_audit_file_atomically(path, |file| file.write_all(line.as_bytes()))
        }
        Err(error) => Err(error.to_string()),
    }
}

fn load_json_env(key: &str) -> Option<Value> {
    env::var(key)
        .ok()
        .and_then(|value| serde_json::from_str(&value).ok())
}

fn write_response(stdout: &mut impl Write, response: &Value) {
    let _ = writeln!(stdout, "{}", response);
    let _ = stdout.flush();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sql_planning_counts_real_statements_and_protects_writes() {
        let select = classify_sql("SELECT 'a;b';");
        assert_eq!(select["statementCount"], 1);
        assert_eq!(select["requiresConfirmation"], false);

        let update = classify_sql("UPDATE items SET name = 'x'\nWHERE id = 1");
        assert_eq!(update["statementCount"], 1);
        assert_eq!(update["dangerous"], false);

        let delete = classify_sql("DELETE FROM items");
        assert_eq!(delete["dangerous"], true);
        assert_eq!(delete["requiresConfirmation"], true);

        let multiple = classify_sql("SELECT 1; /* ; */ SELECT 2;");
        assert_eq!(multiple["statementCount"], 2);

        let comment_drop = classify_sql("/* innocent */\nDROP TABLE users;");
        assert_eq!(comment_drop["kind"], "definition");
        assert_eq!(comment_drop["dangerous"], true);
        assert_eq!(comment_drop["requiresConfirmation"], true);

        let smuggled = classify_sql("SELECT 1; DELETE FROM users;");
        assert_eq!(smuggled["statementCount"], 2);
        assert_eq!(smuggled["dangerous"], true);
        assert_eq!(smuggled["kind"], "mutation");

        let dollar_quoted = classify_sql("SELECT $$a;b;DROP TABLE x$$ AS literal;");
        assert_eq!(dollar_quoted["statementCount"], 1);
        assert_eq!(dollar_quoted["dangerous"], false);
        assert_eq!(dollar_quoted["kind"], "query");

        let cte_delete = classify_sql("WITH x AS (SELECT 1) DELETE FROM items;");
        assert_eq!(cte_delete["dangerous"], true);
        assert_eq!(cte_delete["requiresConfirmation"], true);
    }

    #[test]
    fn sidecar_command_enforces_bounded_timeout_and_reaps_child() {
        let sleeper = PathBuf::from("/bin/sleep");
        if !sleeper.exists() {
            return;
        }
        // Use a tiny shell script that ignores stdin and sleeps so we verify timeout kill + wait.
        let dir =
            std::env::temp_dir().join(format!("macidea-mcp-timeout-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let script = dir.join("hang.sh");
        std::fs::write(&script, "#!/bin/sh\nsleep 10\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mut perms = std::fs::metadata(&script).unwrap().permissions();
            perms.set_mode(0o755);
            std::fs::set_permissions(&script, perms).unwrap();
        }
        let start = Instant::now();
        // Send a payload larger than the OS pipe buffer (256 KiB) to ensure the
        // deadline fires even when the child never reads stdin.
        let large_payload = vec![b'x'; 256 * 1024];
        let err = run_sidecar_command(&script, &large_payload, Duration::from_millis(150))
            .expect_err("hanging sidecar must time out even on full stdin pipe");
        assert!(err.contains("timed out"), "unexpected error: {err}");
        assert!(start.elapsed() < Duration::from_secs(3));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn policy_defaults_to_read_and_can_scope_writes() {
        let policy = json!({
            "default": {"read": true, "write": false},
            "connections": {
                "local": {
                    "write": true,
                    "tables": {"audit": {"write": false}}
                }
            }
        });
        assert!(check_policy(&policy, "local", Some("items"), "read", false).is_ok());
        assert!(check_policy(&policy, "local", Some("items"), "write", true).is_ok());
        assert!(check_policy(&policy, "local", Some("audit"), "write", true).is_err());
        assert!(check_policy(&policy, "unknown", None, "write", true).is_err());
    }

    #[test]
    fn tools_expose_automation_only_database_operations() {
        let listed = tools();
        let names = listed["tools"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|tool| tool["name"].as_str())
            .collect::<Vec<_>>();
        assert!(names.contains(&"db_query"));
        assert!(names.contains(&"db_execute"));
        assert!(!names.iter().any(|name| name.contains("chat")));
        assert!(!names.iter().any(|name| name.contains("agent")));
    }

    #[test]
    fn recovery_reference_rejects_paths_outside_recovery_directory() {
        let root =
            std::env::temp_dir().join(format!("macidea-mcp-recovery-{}", uuid::Uuid::new_v4()));
        let nested = root.join("nested");
        let outside = root.parent().unwrap().join(format!(
            "{}-outside",
            root.file_name().unwrap().to_string_lossy()
        ));
        std::fs::create_dir_all(&nested).unwrap();
        std::fs::write(nested.join("ok.sql"), "SELECT 1;").unwrap();
        std::fs::write(&outside, "SELECT 2;").unwrap();

        let valid = recovery_reference(&root, nested.join("ok.sql").to_str().unwrap()).unwrap();
        assert!(valid.starts_with(std::fs::canonicalize(&root).unwrap()));
        let escape = nested
            .join("..")
            .join("..")
            .join(outside.file_name().unwrap());
        assert!(recovery_reference(&root, escape.to_str().unwrap()).is_err());

        let _ = std::fs::remove_dir_all(&root);
        let _ = std::fs::remove_file(outside);
    }

    #[test]
    fn recovery_and_audit_storage_enforce_private_permissions_no_symlinks_and_atomic_cleanup() {
        let root =
            std::env::temp_dir().join(format!("macidea-mcp-hardening-{}", uuid::Uuid::new_v4()));
        let recovery_dir = root.join("recovery").join("sub");
        let audit_dir = root.join("audit");
        let audit_file = audit_dir.join("events.jsonl");

        ensure_private_directory(&recovery_dir).expect("create private recovery dir");
        append_audit(Some(&audit_file), json!({"action": "backup", "seq": 1}))
            .expect("first atomic audit append");
        append_audit(Some(&audit_file), json!({"action": "write", "seq": 2}))
            .expect("second atomic audit append");

        let lines: Vec<_> = fs::read_to_string(&audit_file)
            .expect("read audit log")
            .lines()
            .map(String::from)
            .collect();
        assert_eq!(lines.len(), 2);
        assert!(lines[0].contains("\"seq\":1"));
        assert!(lines[1].contains("\"seq\":2"));

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let recovery_mode = fs::metadata(&recovery_dir).unwrap().permissions().mode() & 0o777;
            let audit_dir_mode = fs::metadata(&audit_dir).unwrap().permissions().mode() & 0o777;
            let audit_file_mode = fs::metadata(&audit_file).unwrap().permissions().mode() & 0o777;
            assert_eq!(recovery_mode, 0o700, "recovery dir must be 0o700");
            assert_eq!(audit_dir_mode, 0o700, "audit dir must be 0o700");
            assert_eq!(audit_file_mode, 0o600, "audit file must be 0o600");

            // Pre-existing permissive recovery directory owned by current user must be tightened to 0o700.
            let loose_dir = root.join("loose-recovery");
            fs::create_dir(&loose_dir).unwrap();
            fs::set_permissions(&loose_dir, fs::Permissions::from_mode(0o755)).unwrap();
            ensure_private_directory(&loose_dir).expect("tighten existing directory");
            assert_eq!(
                fs::metadata(&loose_dir).unwrap().permissions().mode() & 0o777,
                0o700
            );

            // Symlinked directory, symlinked ancestor with missing child, and symlinked audit file must all be rejected.
            let outside_dir = root.join("outside-dir");
            fs::create_dir(&outside_dir).unwrap();
            let linked_dir = root.join("linked-recovery");
            std::os::unix::fs::symlink(&outside_dir, &linked_dir).unwrap();
            assert!(
                ensure_private_directory(&linked_dir).is_err(),
                "symlinked recovery directory must be rejected"
            );
            let escaped_child = linked_dir.join("new-sub");
            assert!(
                ensure_private_directory(&escaped_child).is_err(),
                "missing directory under symlinked ancestor must be rejected"
            );
            assert!(!outside_dir.join("new-sub").exists());

            let outside_file = root.join("outside.txt");
            fs::write(&outside_file, "preserve-me").unwrap();
            let linked_audit = audit_dir.join("linked.jsonl");
            std::os::unix::fs::symlink(&outside_file, &linked_audit).unwrap();
            assert!(
                append_audit(Some(&linked_audit), json!({"action": "escape"})).is_err(),
                "symlinked audit file must be rejected"
            );
            assert_eq!(fs::read_to_string(&outside_file).unwrap(), "preserve-me");
        }

        // Write failure during atomic creation must leave existing audit log untouched and remove the temp file.
        let before = fs::read_to_string(&audit_file).unwrap();
        let err = create_private_audit_file_atomically(&audit_file, |file| {
            file.write_all(b"partial-corrupt")?;
            Err(io::Error::other("simulated disk full"))
        })
        .expect_err("simulated audit write failure must error");
        assert!(err.contains("simulated disk full"));
        assert_eq!(fs::read_to_string(&audit_file).unwrap(), before);

        // Bounded rotation must rotate before the appended line would exceed max_bytes,
        // tightening a permissive pre-existing log to 0o600 before rotating to `.1`.
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&audit_file, fs::Permissions::from_mode(0o644)).unwrap();
        }
        let rotate_cap = (before.len() as u64) + 8;
        append_audit_bounded(
            &audit_file,
            &json!({"action": "rotate", "seq": 3}),
            rotate_cap,
        )
        .expect("bounded rotation should trigger before exceeding cap");
        // Single record exceeding max_bytes must be rejected rather than overflowing the cap.
        assert!(
            append_audit_bounded(&audit_file, &json!({"action": "too-large", "seq": 4}), 8)
                .is_err(),
            "oversized single audit record must be rejected"
        );
        let rotated = rotated_audit_path(&audit_file).unwrap();
        assert_eq!(fs::read_to_string(&rotated).unwrap(), before);
        assert!(fs::read_to_string(&audit_file)
            .unwrap()
            .contains("\"seq\":3"));
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(&rotated).unwrap().permissions().mode() & 0o777,
                0o600,
                "rotated audit log must be tightened to 0o600"
            );
            assert_eq!(
                fs::metadata(&audit_file).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }

        let leftovers: Vec<_> = fs::read_dir(&audit_dir)
            .unwrap()
            .filter_map(Result::ok)
            .map(|entry| entry.file_name().to_string_lossy().into_owned())
            .filter(|name| name.starts_with(".macidea-audit-"))
            .collect();
        assert!(
            leftovers.is_empty(),
            "leftover audit temp files: {leftovers:?}"
        );

        let _ = fs::remove_dir_all(&root);
    }
}
