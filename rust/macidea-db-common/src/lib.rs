//! Shared SQL AST validation, statement classification, comment/string stripping,
//! and credential redaction used by `macidea-db-sidecar` and `macidea-db-mcp`.
//!
//! Keeping this crate lightweight (no database drivers or async runtimes) lets
//! `macidea-db-sidecar` and `macidea-db-mcp` remain independent executables with
//! distinct security boundaries while sharing one authoritative SQL safety engine.

use serde_json::{json, Value};
use sqlparser::{
    ast::{SetExpr, Statement as SqlAstStatement, With},
    dialect::{
        Dialect, GenericDialect, MsSqlDialect, MySqlDialect, PostgreSqlDialect, SQLiteDialect,
    },
    parser::Parser as SqlParser,
};

/// Parses SQL using the dialect matching `kind` (falling back across supported
/// SQL dialects when `kind` is empty or unrecognized).
pub fn parse_sql_statements(sql: &str, kind: &str) -> Option<Vec<SqlAstStatement>> {
    let dialects: Vec<Box<dyn Dialect>> = match kind {
        "postgresql" => vec![Box::new(PostgreSqlDialect {}), Box::new(GenericDialect {})],
        "mysql" | "mariadb" => vec![Box::new(MySqlDialect {}), Box::new(GenericDialect {})],
        "sqlite" => vec![Box::new(SQLiteDialect {}), Box::new(GenericDialect {})],
        "sqlserver" => vec![Box::new(MsSqlDialect {}), Box::new(GenericDialect {})],
        _ => vec![
            Box::new(GenericDialect {}),
            Box::new(PostgreSqlDialect {}),
            Box::new(MySqlDialect {}),
            Box::new(SQLiteDialect {}),
            Box::new(MsSqlDialect {}),
        ],
    };
    for dialect in dialects {
        if let Ok(statements) = SqlParser::parse_sql(dialect.as_ref(), sql) {
            return Some(statements);
        }
    }
    None
}

/// Returns `true` when any CTE inside `with` performs an INSERT/UPDATE/DELETE/MERGE.
pub fn with_contains_mutation(with: Option<&With>) -> bool {
    let Some(with) = with else {
        return false;
    };
    with.cte_tables.iter().any(|cte| {
        matches!(
            cte.query.body.as_ref(),
            SetExpr::Insert(_) | SetExpr::Update(_) | SetExpr::Delete(_) | SetExpr::Merge(_)
        ) || with_contains_mutation(cte.query.with.as_ref())
    })
}

/// Returns `true` when any CTE inside `with` performs an unqualified UPDATE/DELETE
/// or other dangerous mutation.
pub fn with_contains_unqualified_mutation(with: Option<&With>) -> bool {
    let Some(with) = with else {
        return false;
    };
    with.cte_tables.iter().any(|cte| {
        let dangerous_body = match cte.query.body.as_ref() {
            SetExpr::Update(statement) | SetExpr::Delete(statement) => {
                is_ast_statement_dangerous(statement)
            }
            _ => false,
        };
        dangerous_body || with_contains_unqualified_mutation(cte.query.with.as_ref())
    })
}

/// Returns `true` when an AST statement is strictly read-only.
pub fn is_ast_statement_read_only(statement: &SqlAstStatement) -> bool {
    match statement {
        SqlAstStatement::Query(query) => {
            if with_contains_mutation(query.with.as_ref()) {
                return false;
            }
            match query.body.as_ref() {
                SetExpr::Insert(_)
                | SetExpr::Update(_)
                | SetExpr::Delete(_)
                | SetExpr::Merge(_) => false,
                SetExpr::Select(select) => select.into.is_none(),
                _ => true,
            }
        }
        SqlAstStatement::Explain {
            statement, analyze, ..
        } => !*analyze || is_ast_statement_read_only(statement),
        SqlAstStatement::ExplainTable { .. }
        | SqlAstStatement::ShowTables { .. }
        | SqlAstStatement::ShowColumns { .. }
        | SqlAstStatement::ShowDatabases { .. }
        | SqlAstStatement::ShowSchemas { .. }
        | SqlAstStatement::ShowCreate { .. }
        | SqlAstStatement::ShowFunctions { .. }
        | SqlAstStatement::ShowVariable { .. }
        | SqlAstStatement::ShowVariables { .. }
        | SqlAstStatement::ShowStatus { .. }
        | SqlAstStatement::ShowCollation { .. }
        | SqlAstStatement::ShowViews { .. }
        | SqlAstStatement::ShowObjects { .. } => true,
        SqlAstStatement::Pragma { value, .. } => value.is_none(),
        _ => false,
    }
}

/// Validates that `sql` contains at least one statement and every statement is read-only.
pub fn ensure_read_only_query(sql: &str, kind: &str) -> Result<(), (String, String)> {
    if let Some(statements) = parse_sql_statements(sql, kind) {
        if statements.is_empty() {
            return Err(("invalid_sql".into(), "SQL statement is required".into()));
        }
        if statements.iter().all(is_ast_statement_read_only) {
            return Ok(());
        }
        return Err((
            "read_only_violation".into(),
            "Query endpoint only permits read-only statements; use execute for writes".into(),
        ));
    }
    // Dialect-specific read-only introspection (e.g. EXPLAIN QUERY PLAN, PRAGMA) may not parse
    // under sqlparser; reject anything containing mutating keywords outside comments/strings.
    let stripped = strip_sql_comments_and_strings(sql);
    let mut non_empty_count = 0usize;
    for stmt in stripped.split(';') {
        let upper = stmt
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
            .to_ascii_uppercase();
        if upper.is_empty() {
            continue;
        }
        non_empty_count += 1;
        let starts_read_only = upper.starts_with("SELECT ")
            || upper == "SELECT"
            || upper.starts_with("WITH ")
            || upper.starts_with("SHOW ")
            || upper.starts_with("DESCRIBE ")
            || upper.starts_with("DESC ")
            || upper.starts_with("EXPLAIN ")
            || (upper.starts_with("PRAGMA ") && !upper.contains('='))
            || upper.starts_with("VALUES ");
        let has_mutation_token = upper
            .split(|c: char| !c.is_ascii_alphanumeric() && c != '_')
            .any(|tok| {
                matches!(
                    tok,
                    "INSERT"
                        | "UPDATE"
                        | "DELETE"
                        | "MERGE"
                        | "REPLACE"
                        | "DROP"
                        | "ALTER"
                        | "CREATE"
                        | "TRUNCATE"
                        | "GRANT"
                        | "REVOKE"
                        | "ATTACH"
                        | "DETACH"
                        | "VACUUM"
                        | "REINDEX"
                        | "COPY"
                        | "CALL"
                )
            });
        if !starts_read_only || has_mutation_token {
            return Err((
                "read_only_violation".into(),
                "Query endpoint only permits read-only statements; use execute for writes".into(),
            ));
        }
    }
    if non_empty_count == 0 {
        return Err(("invalid_sql".into(), "SQL statement is required".into()));
    }
    Ok(())
}

/// Returns `true` when an AST statement is destructive (DROP/TRUNCATE/unqualified UPDATE or DELETE).
pub fn is_ast_statement_dangerous(statement: &SqlAstStatement) -> bool {
    match statement {
        SqlAstStatement::Drop { .. }
        | SqlAstStatement::DropFunction { .. }
        | SqlAstStatement::DropProcedure { .. }
        | SqlAstStatement::DropDomain(_)
        | SqlAstStatement::DropTrigger { .. }
        | SqlAstStatement::DropOperator { .. }
        | SqlAstStatement::DropOperatorClass { .. }
        | SqlAstStatement::DropOperatorFamily { .. }
        | SqlAstStatement::DropExtension { .. }
        | SqlAstStatement::Truncate { .. } => true,
        SqlAstStatement::Update(update) => update.selection.is_none(),
        SqlAstStatement::Delete(delete) => delete.selection.is_none(),
        SqlAstStatement::Query(query) => {
            if with_contains_unqualified_mutation(query.with.as_ref()) {
                return true;
            }
            match query.body.as_ref() {
                SetExpr::Update(inner) | SetExpr::Delete(inner) => {
                    is_ast_statement_dangerous(inner)
                }
                _ => false,
            }
        }
        SqlAstStatement::Explain { statement, .. } => is_ast_statement_dangerous(statement),
        _ => false,
    }
}

/// Returns `true` when `sql` contains destructive DDL/DML or RESTORE.
pub fn is_dangerous_sql(sql: &str) -> bool {
    let trimmed = sql.trim();
    if trimmed.eq_ignore_ascii_case("RESTORE") {
        return true;
    }
    if let Some(statements) = parse_sql_statements(sql, "") {
        if !statements.is_empty() {
            return statements.iter().any(is_ast_statement_dangerous);
        }
    }
    let stripped = strip_sql_comments_and_strings(sql);
    for statement in stripped.split(';') {
        let normalized = statement
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
            .to_ascii_uppercase();
        if normalized.is_empty() {
            continue;
        }
        if normalized == "RESTORE"
            || normalized.starts_with("DROP ")
            || normalized.starts_with("TRUNCATE ")
            || (normalized.starts_with("UPDATE ") && !normalized.contains(" WHERE "))
            || (normalized.starts_with("DELETE ") && !normalized.contains(" WHERE "))
            || (normalized.starts_with("WITH ")
                && ((normalized.contains(" DELETE ") || normalized.contains(" UPDATE "))
                    && !normalized.contains(" WHERE ")))
        {
            return true;
        }
    }
    false
}

/// Classifies an AST statement into `"query"`, `"mutation"`, `"definition"`, or `"unknown"`.
pub fn statement_kind(statement: &SqlAstStatement) -> &'static str {
    match statement {
        SqlAstStatement::Query(query) => {
            if with_contains_mutation(query.with.as_ref())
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
        | SqlAstStatement::DropDomain(_)
        | SqlAstStatement::DropTrigger { .. }
        | SqlAstStatement::DropOperator { .. }
        | SqlAstStatement::DropOperatorClass { .. }
        | SqlAstStatement::DropOperatorFamily { .. }
        | SqlAstStatement::DropExtension { .. }
        | SqlAstStatement::Truncate { .. } => "definition",
        _ => "unknown",
    }
}

/// Produces the structured SQL classification payload used by MCP planning tools.
pub fn classify_sql(sql: &str) -> Value {
    if let Some(statements) = parse_sql_statements(sql, "") {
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
            let dangerous = statements.iter().any(is_ast_statement_dangerous);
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
    json!({
        "kind": kind,
        "requiresConfirmation": dangerous || kind == "unknown",
        "dangerous": dangerous,
        "statementCount": statement_count
    })
}

/// Returns the byte length of a PostgreSQL dollar-quote delimiter (`$$` or `$tag$`) at `start`.
pub fn dollar_quote_tag(bytes: &[u8], start: usize) -> Option<usize> {
    if start >= bytes.len() || bytes[start] != b'$' {
        return None;
    }
    let mut i = start + 1;
    while i < bytes.len() {
        let b = bytes[i];
        if b == b'$' {
            return Some(i + 1 - start);
        }
        if !(b.is_ascii_alphanumeric() || b == b'_') {
            return None;
        }
        i += 1;
    }
    None
}

/// Replaces SQL comments, single-quoted strings, and PostgreSQL dollar-quoted strings
/// with spaces so fallback keyword scanning never matches inside literals or comments.
pub fn strip_sql_comments_and_strings(sql: &str) -> String {
    let bytes = sql.as_bytes();
    let mut out = String::with_capacity(sql.len());
    let mut i = 0;
    while i < bytes.len() {
        if i + 1 < bytes.len() && bytes[i] == b'-' && bytes[i + 1] == b'-' {
            while i < bytes.len() && bytes[i] != b'\n' {
                i += 1;
            }
            out.push(' ');
            continue;
        }
        if i + 1 < bytes.len() && bytes[i] == b'/' && bytes[i + 1] == b'*' {
            i += 2;
            let mut depth = 1usize;
            while i + 1 < bytes.len() && depth > 0 {
                if bytes[i] == b'/' && bytes[i + 1] == b'*' {
                    depth += 1;
                    i += 2;
                } else if bytes[i] == b'*' && bytes[i + 1] == b'/' {
                    depth -= 1;
                    i += 2;
                } else {
                    i += 1;
                }
            }
            out.push(' ');
            continue;
        }
        if bytes[i] == b'$' {
            if let Some(tag_len) = dollar_quote_tag(bytes, i) {
                let tag = &bytes[i..i + tag_len];
                out.push(' ');
                i += tag_len;
                while i + tag_len <= bytes.len() {
                    if &bytes[i..i + tag_len] == tag {
                        i += tag_len;
                        break;
                    }
                    i += 1;
                }
                continue;
            }
        }
        if bytes[i] == b'\'' {
            out.push(' ');
            i += 1;
            while i < bytes.len() {
                if bytes[i] == b'\\' && i + 1 < bytes.len() {
                    i += 2;
                    continue;
                }
                if bytes[i] == b'\'' {
                    i += 1;
                    if i < bytes.len() && bytes[i] == b'\'' {
                        i += 1;
                        continue;
                    }
                    break;
                }
                i += 1;
            }
            continue;
        }
        if let Some(ch) = sql[i..].chars().next() {
            out.push(ch);
            i += ch.len_utf8();
        } else {
            break;
        }
    }
    out
}

/// Counts non-empty SQL statements while respecting comments, quotes, and dollar-quoted blocks.
pub fn count_sql_statements(sql: &str) -> usize {
    let mut count = 0;
    let mut has_content = false;
    let mut quote: Option<u8> = None;
    let mut line_comment = false;
    let mut block_comment_depth: usize = 0;
    let bytes = sql.as_bytes();
    let mut index = 0;

    while index < bytes.len() {
        let b = bytes[index];
        let next = bytes.get(index + 1).copied();
        if line_comment {
            if b == b'\n' {
                line_comment = false;
            }
            index += 1;
            continue;
        }
        if block_comment_depth > 0 {
            if b == b'/' && next == Some(b'*') {
                block_comment_depth += 1;
                index += 2;
            } else if b == b'*' && next == Some(b'/') {
                block_comment_depth -= 1;
                index += 2;
            } else {
                index += 1;
            }
            continue;
        }
        if let Some(active_quote) = quote {
            if b == active_quote {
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
        if b == b'-' && next == Some(b'-') {
            line_comment = true;
            index += 2;
            continue;
        }
        if b == b'/' && next == Some(b'*') {
            block_comment_depth = 1;
            index += 2;
            continue;
        }
        if b == b'$' {
            if let Some(tag_len) = dollar_quote_tag(bytes, index) {
                let tag = &bytes[index..index + tag_len];
                has_content = true;
                index += tag_len;
                while index + tag_len <= bytes.len() {
                    if &bytes[index..index + tag_len] == tag {
                        index += tag_len;
                        break;
                    }
                    index += 1;
                }
                continue;
            }
        }
        if matches!(b, b'\'' | b'"' | b'`') {
            quote = Some(b);
            has_content = true;
            index += 1;
            continue;
        }
        if b == b';' {
            if has_content {
                count += 1;
                has_content = false;
            }
        } else if !b.is_ascii_whitespace() {
            has_content = true;
        }
        index += 1;
    }
    if has_content {
        count += 1;
    }
    count
}

/// Redacts occurrences of `password` from diagnostic/error strings.
pub fn redact(mut message: String, password: &str) -> String {
    if !password.is_empty() {
        message = message.replace(password, "***");
    }
    message
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn read_only_guard_blocks_cte_and_select_into_mutations() {
        assert!(ensure_read_only_query("SELECT 1", "sqlite").is_ok());
        assert!(ensure_read_only_query(
            "WITH d AS (DELETE FROM users RETURNING *) SELECT * FROM d",
            "postgresql"
        )
        .is_err());
        assert!(
            ensure_read_only_query("SELECT * INTO copy_users FROM users", "postgresql").is_err()
        );
    }

    #[test]
    fn dangerous_sql_catches_unqualified_updates_and_drops() {
        assert!(is_dangerous_sql("DROP TABLE users"));
        assert!(is_dangerous_sql("UPDATE users SET active = 0"));
        assert!(!is_dangerous_sql(
            "UPDATE users SET active = 0 WHERE id = 1"
        ));
        assert!(is_dangerous_sql(
            "WITH d AS (DELETE FROM users RETURNING *) SELECT * FROM d"
        ));
    }

    #[test]
    fn classify_and_count_respect_dollar_quotes_and_nested_comments() {
        let sql = "/* outer /* inner; */ */ SELECT $$a;b;c$$; SELECT 2;";
        assert_eq!(count_sql_statements(sql), 2);
        let classified = classify_sql(sql);
        assert_eq!(classified["kind"], "query");
        assert_eq!(classified["statementCount"], 2);
        assert_eq!(classified["dangerous"], false);
    }

    #[test]
    fn redact_masks_non_empty_secrets() {
        assert_eq!(
            redact("auth failed for secret123".to_string(), "secret123"),
            "auth failed for ***"
        );
        assert_eq!(redact("unchanged".to_string(), ""), "unchanged");
    }
}
