//! Validation and routing from versioned command names to their owning domains.

use crate::git;
use crate::project;
use crate::protocol::{CoreCommand, CoreError, CoreRequest, CoreResponse, ErrorCode};
use serde_json::json;

pub fn execute_json(request: &str) -> String {
    let response = execute(request);
    serde_json::to_string(&response).unwrap_or_else(|_| {
        serde_json::to_string(&CoreResponse::failure(
            None,
            CoreError::new(ErrorCode::Unknown, "Could not encode core response"),
        ))
        .expect("fallback response should encode")
    })
}

struct DispatchContext {
    id: Option<String>,
    payload: serde_json::Value,
}

impl DispatchContext {
    fn decode<Req: serde::de::DeserializeOwned>(
        self,
        invalid_message: &str,
    ) -> Result<(Option<String>, Req), CoreResponse> {
        let id = self.id;
        serde_json::from_value::<Req>(self.payload)
            .map(|req| (id.clone(), req))
            .map_err(|error| {
                CoreResponse::failure(
                    id,
                    CoreError::new(ErrorCode::InvalidRequest, invalid_message)
                        .with_details(error.to_string()),
                )
            })
    }

    fn run<Req, Res>(
        self,
        invalid_message: &str,
        encode_message: &str,
        handler: fn(Req) -> Result<Res, CoreError>,
    ) -> CoreResponse
    where
        Req: serde::de::DeserializeOwned,
        Res: serde::Serialize,
    {
        match self.decode::<Req>(invalid_message) {
            Ok((id, req)) => match handler(req) {
                Ok(data) => {
                    CoreResponse::success(id, serde_json::to_value(data).expect(encode_message))
                }
                Err(error) => CoreResponse::failure(id, error),
            },
            Err(response) => response,
        }
    }

    fn ok<Req, Res>(
        self,
        invalid_message: &str,
        encode_message: &str,
        handler: fn(Req) -> Res,
    ) -> CoreResponse
    where
        Req: serde::de::DeserializeOwned,
        Res: serde::Serialize,
    {
        match self.decode::<Req>(invalid_message) {
            Ok((id, req)) => CoreResponse::success(
                id,
                serde_json::to_value(handler(req)).expect(encode_message),
            ),
            Err(response) => response,
        }
    }

    fn value<Req>(
        self,
        invalid_message: &str,
        handler: fn(Req) -> Result<serde_json::Value, CoreError>,
    ) -> CoreResponse
    where
        Req: serde::de::DeserializeOwned,
    {
        match self.decode::<Req>(invalid_message) {
            Ok((id, req)) => match handler(req) {
                Ok(data) => CoreResponse::success(id, data),
                Err(error) => CoreResponse::failure(id, error),
            },
            Err(response) => response,
        }
    }

    fn unit<Req>(
        self,
        invalid_message: &str,
        ok_value: serde_json::Value,
        handler: fn(Req) -> Result<(), CoreError>,
    ) -> CoreResponse
    where
        Req: serde::de::DeserializeOwned,
    {
        match self.decode::<Req>(invalid_message) {
            Ok((id, req)) => match handler(req) {
                Ok(()) => CoreResponse::success(id, ok_value),
                Err(error) => CoreResponse::failure(id, error),
            },
            Err(response) => response,
        }
    }
}

fn execute(request: &str) -> CoreResponse {
    let parsed: CoreRequest = match serde_json::from_str(request) {
        Ok(request) => request,
        Err(error) => {
            return CoreResponse::failure(
                None,
                CoreError::new(ErrorCode::InvalidRequest, "Invalid JSON request")
                    .with_details(error.to_string()),
            )
        }
    };
    let id = parsed.id.clone();
    let response_id = id.clone();
    let operation_id = parsed.operation_id.clone().or_else(|| id.clone());
    let _cancellation_scope = crate::protocol::cancellation::Scope::begin(
        operation_id.clone(),
        parsed.timeout_milliseconds,
    );
    crate::git::execution_events::request_started(operation_id.as_deref());
    if let Err(error) = crate::protocol::cancellation::check() {
        return CoreResponse::failure(id, error);
    }
    let _git_policy = match crate::git::execution_policy::Scope::begin(parsed.git_execution) {
        Ok(scope) => scope,
        Err(error) => return CoreResponse::failure(id, error),
    };
    let Some(command) = CoreCommand::parse(&parsed.command) else {
        return CoreResponse::failure(
            id,
            CoreError::new(ErrorCode::NotSupported, "Unsupported core command")
                .with_details(parsed.command),
        );
    };

    let ctx = DispatchContext {
        id: id.clone(),
        payload: parsed.payload,
    };
    let response = match command {
        CoreCommand::Ping => CoreResponse::success(
            id,
            json!({
                "protocolVersion": 1,
                "coreVersion": env!("CARGO_PKG_VERSION")
            }),
        ),
        CoreCommand::WorkspaceSnapshot => ctx.run(
            "Invalid workspace snapshot request",
            "snapshot should encode",
            project::snapshot,
        ),
        CoreCommand::WorkspaceRepositories => ctx.run(
            "Invalid workspace repositories request",
            "workspace repositories should encode",
            git::workspace_repositories,
        ),
        CoreCommand::WorkspaceSearchIndexPolicy => ctx.run(
            "Invalid search index policy request",
            "search index policy should encode",
            project::cache_policy,
        ),
        CoreCommand::WorkspaceSearchIndexWarm => ctx.run(
            "Invalid search index request",
            "search index status should encode",
            project::warm_search_index,
        ),
        CoreCommand::WorkspaceSearchIndexUpdate => ctx.run(
            "Invalid search index update",
            "search index status should encode",
            project::update_search_index,
        ),
        CoreCommand::WorkspaceSearchIndexInvalidate => ctx.unit(
            "Invalid search index request",
            json!({}),
            project::invalidate_search_index,
        ),
        CoreCommand::WorkspaceSearch => ctx.run(
            "Invalid search request",
            "search should encode",
            project::search,
        ),
        CoreCommand::WorkspaceSearchEverywhere => ctx.run(
            "Invalid Search Everywhere request",
            "search everywhere should encode",
            project::search_everywhere,
        ),
        CoreCommand::WorkspaceDocumentSymbols => ctx.run(
            "Invalid document symbols request",
            "document symbols should encode",
            project::document_symbols,
        ),
        CoreCommand::WorkspaceReplacePreview => ctx.run(
            "Invalid replacement preview request",
            "replacement preview should encode",
            project::replace_preview,
        ),
        CoreCommand::FileRead => ctx.run(
            "Invalid file read request",
            "file response should encode",
            project::read_file,
        ),
        CoreCommand::FileWrite => ctx.run(
            "Invalid file write request",
            "file response should encode",
            project::write_file,
        ),
        CoreCommand::DocumentLifecycle => ctx.run(
            "Invalid document lifecycle request",
            "document lifecycle decision should encode",
            project::decide_document_lifecycle,
        ),
        CoreCommand::HistoryRecord => ctx.run(
            "Invalid history record request",
            "history response should encode",
            crate::project::record,
        ),
        CoreCommand::HistoryEntries => ctx.run(
            "Invalid history entries request",
            "history entries should encode",
            crate::project::entries,
        ),
        CoreCommand::HistoryContent => ctx.value("Invalid history content request", |req| {
            crate::project::content(req).map(|text| json!({"text": text}))
        }),
        CoreCommand::HistoryRelocate => ctx.unit(
            "Invalid history relocate request",
            json!({"relocated": true}),
            crate::project::relocate,
        ),
        CoreCommand::HistoryRename => ctx.run(
            "Invalid history rename request",
            "history entry should encode",
            crate::project::rename,
        ),
        CoreCommand::HistoryDelete => ctx.unit(
            "Invalid history delete request",
            json!({"deleted": true}),
            crate::project::delete,
        ),
        CoreCommand::MarkdownRender => ctx.run(
            "Invalid Markdown render request",
            "Markdown render response should encode",
            crate::project::render,
        ),
        CoreCommand::DebugCreateSession => ctx.run(
            "Invalid debug create-session request",
            "Debug session update should encode",
            crate::debug::create_session,
        ),
        CoreCommand::DebugLaunch => ctx.run(
            "Invalid debug launch request",
            "Debug launch update should encode",
            crate::debug::launch,
        ),
        CoreCommand::DebugJavaTestLaunch => ctx.run(
            "Invalid Java test debug launch request",
            "Java test debug launch configuration should encode",
            crate::debug::java_test_launch,
        ),
        CoreCommand::DebugSteppingFilters => ctx.run(
            "Invalid debug stepping-filters request",
            "Debug stepping filters should encode",
            crate::debug::stepping_filters,
        ),
        CoreCommand::DebugRelocateBreakpoints => ctx.run(
            "Invalid debug relocate-breakpoints request",
            "Debug breakpoint relocation should encode",
            crate::debug::relocate_breakpoints,
        ),
        CoreCommand::DebugSetBreakpoints => ctx.run(
            "Invalid debug set-breakpoints request",
            "Debug breakpoint update should encode",
            crate::debug::set_breakpoints,
        ),
        CoreCommand::DebugSetExceptionBreakpoints => ctx.run(
            "Invalid debug set-exception-breakpoints request",
            "Debug exception breakpoint update should encode",
            crate::debug::set_exception_breakpoints,
        ),
        CoreCommand::DebugSetFunctionBreakpoints => ctx.run(
            "Invalid debug set-function-breakpoints request",
            "Debug function breakpoint update should encode",
            crate::debug::set_function_breakpoints,
        ),
        CoreCommand::DebugDataBreakpointInfo => ctx.run(
            "Invalid debug data-breakpoint-info request",
            "Debug data breakpoint info update should encode",
            crate::debug::data_breakpoint_info,
        ),
        CoreCommand::DebugSetDataBreakpoints => ctx.run(
            "Invalid debug set-data-breakpoints request",
            "Debug data breakpoint update should encode",
            crate::debug::set_data_breakpoints,
        ),
        CoreCommand::DebugSetVariable => ctx.run(
            "Invalid debug set-variable request",
            "Debug variable update should encode",
            crate::debug::set_variable,
        ),
        CoreCommand::DebugCancelOperation => ctx.run(
            "Invalid debug cancel-operation request",
            "Debug cancellation update should encode",
            crate::debug::cancel_operation,
        ),
        CoreCommand::DebugExecute => ctx.run(
            "Invalid debug execute request",
            "Debug execution update should encode",
            crate::debug::execute,
        ),
        CoreCommand::DebugInspect => ctx.run(
            "Invalid debug inspect request",
            "Debug inspection update should encode",
            crate::debug::inspect,
        ),
        CoreCommand::DebugReceive => ctx.run(
            "Invalid debug receive request",
            "Debug receive update should encode",
            crate::debug::receive,
        ),
        CoreCommand::DebugRunInTerminalResponse => ctx.run(
            "Invalid debug run-in-terminal response",
            "Debug run-in-terminal response update should encode",
            crate::debug::run_in_terminal_response,
        ),
        CoreCommand::DebugDisconnect => ctx.run(
            "Invalid debug disconnect request",
            "Debug disconnect update should encode",
            crate::debug::disconnect,
        ),
        CoreCommand::DebugDestroySession => ctx.unit(
            "Invalid debug destroy-session request",
            json!({"destroyed": true}),
            crate::debug::destroy_session,
        ),
        CoreCommand::LspApplyTextEdits => ctx.run(
            "Invalid LSP text edit request",
            "LSP text edit response should encode",
            crate::lsp::apply_text_edits,
        ),
        CoreCommand::EditorLineEdit => ctx.run(
            "Invalid editor line edit request",
            "Editor line edit response should encode",
            crate::editor::line_edit,
        ),
        CoreCommand::EditorLineCommentToken => ctx.ok(
            "Invalid editor line comment token request",
            "Comment token response should encode",
            crate::editor::line_comment_token,
        ),
        CoreCommand::EditorFoldRegions => ctx.ok(
            "Invalid editor fold regions request",
            "Editor fold regions should encode",
            crate::editor::fold_regions,
        ),
        CoreCommand::EditorStructuredInspect => ctx.ok(
            "Invalid structured inspect request",
            "Structured inspect should encode",
            crate::editor::structured_inspect,
        ),
        CoreCommand::EditorStructuredTransform => ctx.run(
            "Invalid structured transform request",
            "Structured transform should encode",
            crate::editor::structured_transform,
        ),
        CoreCommand::EditorComputeDiff => ctx.ok(
            "Invalid editor diff request",
            "Editor diff response should encode",
            crate::editor::compute_diff,
        ),
        CoreCommand::EditorComputeIntralineBatch => ctx.ok(
            "Invalid editor intraline batch request",
            "Editor intraline batch response should encode",
            crate::editor::compute_intraline_batch,
        ),
        CoreCommand::LspPlainSnippet => ctx.ok(
            "Invalid LSP snippet request",
            "LSP snippet response should encode",
            crate::lsp::plain_snippet,
        ),
        CoreCommand::LspBuiltinCompletions => ctx.run(
            "Invalid LSP completion request",
            "LSP completion response should encode",
            crate::lsp::builtin_completions,
        ),
        CoreCommand::LspBuiltinHover => ctx.run(
            "Invalid LSP hover request",
            "LSP hover response should encode",
            crate::lsp::builtin_hover,
        ),
        CoreCommand::LspBuiltinSignatureHelp => ctx.run(
            "Invalid LSP signature help request",
            "LSP signature help response should encode",
            crate::lsp::builtin_signature_help,
        ),
        CoreCommand::LspBuiltinNavigation => ctx.run(
            "Invalid LSP navigation request",
            "LSP navigation response should encode",
            crate::lsp::builtin_navigation,
        ),
        CoreCommand::LspStartServer => ctx.run(
            "Invalid LSP start-server request",
            "LSP start-server response should encode",
            crate::lsp::start_server,
        ),
        CoreCommand::LspJdtWorkspaceKey => ctx.ok(
            "Invalid JDT LS workspace-key request",
            "JDT LS workspace key should encode",
            crate::lsp::resolve_workspace_key,
        ),
        CoreCommand::JavaWorkspacePolicy => ctx.run(
            "Invalid Java workspace-policy request",
            "Java workspace policy should encode",
            crate::lsp::java_workspace_policy,
        ),
        CoreCommand::JavaJdtCacheRetention => ctx.run(
            "Invalid JDT LS cache-retention request",
            "JDT LS cache retention should encode",
            crate::lsp::jdt_cache_retention,
        ),
        CoreCommand::JavaJdtWorkspaceFingerprint => ctx.run(
            "Invalid JDT LS workspace-fingerprint request",
            "JDT LS workspace fingerprint should encode",
            crate::lsp::jdt_workspace_fingerprint,
        ),
        CoreCommand::LspStopServer => ctx.run(
            "Invalid LSP stop-server request",
            "LSP stop-server response should encode",
            crate::lsp::stop_server,
        ),
        CoreCommand::LspSyncDocument => ctx.run(
            "Invalid LSP sync-document request",
            "LSP sync-document response should encode",
            crate::lsp::sync_document,
        ),
        CoreCommand::LspWorkspaceFilesChanged => ctx.run(
            "Invalid LSP workspace-files-changed request",
            "LSP workspace-files-changed response should encode",
            crate::lsp::workspace_files_changed,
        ),
        CoreCommand::LspCloseDocument => ctx.run(
            "Invalid LSP close-document request",
            "LSP close-document response should encode",
            crate::lsp::close_document,
        ),
        CoreCommand::LspRequest => ctx.run(
            "Invalid semantic LSP request",
            "Semantic LSP response should encode",
            crate::lsp::semantic_request,
        ),
        CoreCommand::JavaNavigationMarkers => ctx.run(
            "Invalid Java navigation-markers request",
            "Java navigation marker operation should encode",
            crate::lsp::java_navigation_markers,
        ),
        CoreCommand::JavaResolveNavigation => ctx.run(
            "Invalid Java resolve-navigation request",
            "Java navigation resolution operation should encode",
            crate::lsp::java_resolve_navigation,
        ),
        CoreCommand::LspCancelOperation => ctx.run(
            "Invalid LSP cancellation request",
            "LSP cancellation response should encode",
            crate::lsp::cancel_operation,
        ),
        CoreCommand::LspPollEvents => ctx.run(
            "Invalid LSP poll-events request",
            "LSP poll-events response should encode",
            crate::lsp::poll_events,
        ),
        CoreCommand::LspWaitEvents => ctx.run(
            "Invalid LSP wait-events request",
            "LSP wait-events response should encode",
            crate::lsp::wait_events,
        ),
        CoreCommand::LspDestroyServer => ctx.run(
            "Invalid LSP destroy-server request",
            "LSP destroy-server response should encode",
            crate::lsp::destroy_server,
        ),
        CoreCommand::JavaRunConfigurations => ctx.run(
            "Invalid Java run configuration request",
            "Java run configuration response should encode",
            crate::languages::run_configurations,
        ),
        CoreCommand::ExecutionNormalizeProjectMetadata => {
            match serde_json::from_value::<crate::execution::ProjectMetadataRequest>(ctx.payload)
                .map_err(|_| {
                    CoreError::new(
                        ErrorCode::InvalidRequest,
                        "Invalid project metadata request",
                    )
                })
                .and_then(crate::execution::normalize_project_metadata)
            {
                Ok(data) => CoreResponse::success(id, data),
                Err(error) => CoreResponse::failure(id, error),
            }
        }
        CoreCommand::RunConfigInspect => ctx.value(
            "Invalid run configuration inspect request",
            crate::execution::inspect,
        ),
        CoreCommand::RunConfigGenerate => ctx.value(
            "Invalid run configuration generate request",
            crate::execution::generate,
        ),
        CoreCommand::RunConfigResolve => ctx.value(
            "Invalid run configuration resolve request",
            crate::execution::resolve,
        ),
        CoreCommand::RunConfigUpdateOptions => ctx.value(
            "Invalid run options request",
            crate::execution::update_options,
        ),
        CoreCommand::RunConfigSaveEditorChanges => ctx.value(
            "Invalid run configuration editor request",
            crate::execution::save_editor_changes,
        ),
        CoreCommand::RunConfigCreateLaunchPlan => ctx.value(
            "Invalid launch plan request",
            crate::execution::create_launch_plan,
        ),
        CoreCommand::JavaCodeVision => ctx.run(
            "Invalid Java code vision request",
            "Java code vision response should encode",
            crate::languages::code_vision,
        ),
        CoreCommand::JavaClassName => ctx.run(
            "Invalid Java class name request",
            "Java class name response should encode",
            crate::languages::class_name,
        ),
        CoreCommand::JavaSourceDefinition => ctx.run(
            "Invalid Java source definition request",
            "Java source definition should encode",
            crate::languages::source_definition,
        ),
        CoreCommand::JavaStructure => ctx.run(
            "Invalid Java structure request",
            "Java structure response should encode",
            crate::languages::structure,
        ),
        CoreCommand::GitStatus => ctx.run(
            "Invalid Git status request",
            "Git response should encode",
            git::status,
        ),
        CoreCommand::GitWatchContext => ctx.run(
            "Invalid Git watch context request",
            "Git watch context should encode",
            git::watch_context,
        ),
        CoreCommand::GitWorktrees => ctx.run(
            "Invalid Git worktrees request",
            "Git worktrees should encode",
            git::worktrees,
        ),
        CoreCommand::GitPullRequestContext => ctx.run(
            "Invalid Git pull request context request",
            "Git pull request context should encode",
            git::pull_request_context,
        ),
        CoreCommand::GitCommand => ctx.run(
            "Invalid Git command request",
            "Git command response should encode",
            git::command,
        ),
        CoreCommand::GitRebasePreview => ctx.run(
            "Invalid rebase preview request",
            "Rebase preview should encode",
            git::rebase_preview,
        ),
        CoreCommand::GitRebaseStart => ctx.run(
            "Invalid rebase start request",
            "Rebase start should encode",
            git::rebase_start,
        ),
        CoreCommand::GitRebaseSession => ctx.run(
            "Invalid rebase session request",
            "Rebase session should encode",
            git::rebase_session,
        ),
        CoreCommand::GitRebaseControl => ctx.run(
            "Invalid rebase control request",
            "Rebase control should encode",
            git::rebase_control,
        ),
        CoreCommand::GitRepositorySetup => ctx.run(
            "Invalid Git setup request",
            "Git setup should encode",
            git::repository_setup,
        ),
        CoreCommand::GitInitialize => ctx.run(
            "Invalid Git setup request",
            "Git setup should encode",
            git::initialize_repository,
        ),
        CoreCommand::GitConfigureIdentity => ctx.run(
            "Invalid Git setup request",
            "Git setup should encode",
            git::configure_identity,
        ),
        CoreCommand::GitPatchExport => ctx.run(
            "Invalid patch export request",
            "Patch export should encode",
            git::export_patch,
        ),
        CoreCommand::GitPatchPreview => ctx.run(
            "Invalid patch preview request",
            "Patch preview should encode",
            git::preview_patch,
        ),
        CoreCommand::GitPatchApply => ctx.run(
            "Invalid patch apply request",
            "Patch apply should encode",
            git::apply_patch_reviewed,
        ),
        CoreCommand::GitHistoryRewritePreview => ctx.run(
            "Invalid history rewrite preview request",
            "History rewrite preview should encode",
            git::history_rewrite_preview,
        ),
        CoreCommand::GitWrite => ctx.run(
            "Invalid Git write request",
            "Git write response should encode",
            git::write,
        ),
        CoreCommand::GitAuthRespond => {
            #[derive(serde::Deserialize)]
            #[serde(rename_all = "camelCase", deny_unknown_fields)]
            struct Reply {
                request_id: String,
                answer: Option<String>,
            }
            match serde_json::from_value::<Reply>(ctx.payload) {
                Ok(reply) => CoreResponse::success(
                    id,
                    json!({ "accepted": macidea_git_host::authentication::respond(&reply.request_id, reply.answer) }),
                ),
                Err(_) => CoreResponse::failure(
                    id,
                    CoreError::new(
                        ErrorCode::InvalidRequest,
                        "Invalid Git authentication response",
                    ),
                ),
            }
        }
        CoreCommand::GitExecutionInspect | CoreCommand::GitExecutionConfigure => {
            match git::configuration::dispatch(
                ctx.payload,
                matches!(command, CoreCommand::GitExecutionConfigure),
            ) {
                Ok(value) => CoreResponse::success(id, value),
                Err(error) => CoreResponse::failure(id, error),
            }
        }
        CoreCommand::GitRemoteUrl => match git::configuration::remote_url(ctx.payload) {
            Ok(value) => CoreResponse::success(id, value),
            Err(error) => CoreResponse::failure(id, error),
        },
        CoreCommand::GitConsolePresentation => ctx.run(
            "Invalid Git console snapshot",
            "Console presentation should encode",
            git::console::present,
        ),
        CoreCommand::GitFetchPlan => ctx.run(
            "Invalid Fetch plan request",
            "Fetch plan should encode",
            git::fetch_plan,
        ),
        CoreCommand::GitDiff => ctx.run(
            "Invalid Git diff request",
            "Git diff response should encode",
            git::diff,
        ),
        CoreCommand::GitApply => ctx.run(
            "Invalid Git apply request",
            "Git apply response should encode",
            git::apply,
        ),
        CoreCommand::GitHistory => ctx.run(
            "Invalid Git history request",
            "Git history response should encode",
            git::history,
        ),
        CoreCommand::GitReferences => ctx.run(
            "Invalid Git references request",
            "Git references response should encode",
            git::references,
        ),
        CoreCommand::GitHistoryPage => ctx.run(
            "Invalid Git history page request",
            "Git history page response should encode",
            git::history_page,
        ),
        CoreCommand::GitHistoryCursorClose => ctx.run(
            "Invalid Git history cursor close request",
            "Git history cursor close response should encode",
            git::close_history_cursor,
        ),
        CoreCommand::GitPushPreview => ctx.run(
            "Invalid Git push preview request",
            "Git push preview response should encode",
            git::push_preview,
        ),
        CoreCommand::GitCommit => ctx.run(
            "Invalid Git commit request",
            "Git commit response should encode",
            git::commit,
        ),
        CoreCommand::GitCommitFiles => ctx.run(
            "Invalid Git commit files request",
            "Git commit files response should encode",
            git::commit_files,
        ),
        CoreCommand::GitComparison => ctx.run(
            "Invalid Git comparison request",
            "Git comparison response should encode",
            git::comparison,
        ),
        CoreCommand::GitStashes => ctx.run(
            "Invalid Git stashes request",
            "Git stashes response should encode",
            git::stashes,
        ),
        CoreCommand::GitCheckoutPreflight => ctx.run(
            "Invalid Git checkout preflight request",
            "Git checkout preflight response should encode",
            git::checkout_preflight,
        ),
        CoreCommand::GitPullPreflight => ctx.run(
            "Invalid Git pull preflight request",
            "Git pull preflight response should encode",
            git::pull_preflight,
        ),
        CoreCommand::GitConflictMarkers => ctx.run(
            "Invalid Git conflict marker request",
            "Git conflict marker response should encode",
            git::conflict_marker_paths,
        ),
        CoreCommand::GitIntegrationPreflight => ctx.run(
            "Invalid Git integration preflight request",
            "Git integration preflight response should encode",
            git::integration_preflight,
        ),
        CoreCommand::GitOperationState => ctx.run(
            "Invalid Git operation state request",
            "Git operation state response should encode",
            git::operation_state,
        ),
        CoreCommand::GitBlame => ctx.run(
            "Invalid Git blame request",
            "Git blame response should encode",
            git::blame,
        ),
        CoreCommand::GitHubParseRemote => ctx.run(
            "Invalid GitHub remote request",
            "GitHub repository should encode",
            crate::github::parse_remote,
        ),
        CoreCommand::GitHubRequestPlan => ctx.run(
            "Invalid GitHub request plan",
            "GitHub request plan should encode",
            crate::github::request_plan,
        ),
        CoreCommand::GitHubNormalizeResponse => {
            ctx.value("Invalid GitHub response", crate::github::normalize_response)
        }
        CoreCommand::DiagnosticsRedactText => ctx.ok(
            "Invalid diagnostics redact request",
            "Diagnostics redact response should encode",
            crate::diagnostics::redact_text,
        ),
        CoreCommand::DiagnosticsBuildManifest => ctx.ok(
            "Invalid diagnostics manifest request",
            "Diagnostics manifest response should encode",
            crate::diagnostics::build_manifest,
        ),
    };
    if response.is_success() {
        match crate::protocol::cancellation::check() {
            Ok(()) => response,
            Err(error) => CoreResponse::failure(response_id, error),
        }
    } else {
        response
    }
}

#[cfg(test)]
mod tests {
    use super::execute_json;
    use serde_json::{json, Value};

    #[test]
    fn routes_semantic_lsp_runtime_commands() {
        let unknown_session = "missing-runtime-session";
        let requests = [
            json!({
                "command": "lsp.stopServer",
                "payload": { "sessionId": unknown_session }
            }),
            json!({
                "command": "lsp.syncDocument",
                "payload": {
                    "sessionId": unknown_session,
                    "uri": "file:///tmp/main.go",
                    "languageId": "go",
                    "text": "package main\n"
                }
            }),
            json!({
                "command": "lsp.closeDocument",
                "payload": {
                    "sessionId": unknown_session,
                    "uri": "file:///tmp/main.go"
                }
            }),
            json!({
                "command": "lsp.request",
                "payload": {
                    "sessionId": unknown_session,
                    "operationId": "completion-1",
                    "operation": "completion",
                    "uri": "file:///tmp/main.go",
                    "position": { "line": 0, "utf16Column": 0 }
                }
            }),
            json!({
                "command": "lsp.cancelOperation",
                "payload": {
                    "sessionId": unknown_session,
                    "operationId": "completion-1"
                }
            }),
            json!({
                "command": "lsp.pollEvents",
                "payload": { "sessionId": unknown_session }
            }),
            json!({
                "command": "lsp.waitEvents",
                "payload": { "sessionId": unknown_session }
            }),
            json!({
                "command": "lsp.destroyServer",
                "payload": { "sessionId": unknown_session }
            }),
        ];

        for request in requests {
            let response: Value =
                serde_json::from_str(&execute_json(&request.to_string())).unwrap();
            assert_eq!(response["ok"], false, "request should reach the runtime");
            assert_eq!(response["error"]["code"], "invalid_request");
            assert_eq!(response["error"]["details"], unknown_session);
        }

        let invalid_start: Value = serde_json::from_str(&execute_json(
            &json!({
                "command": "lsp.startServer",
                "payload": {
                    "providerId": "go",
                    "executablePath": "",
                    "rootUri": "file:///tmp/project",
                    "workingDirectory": "/tmp/project"
                }
            })
            .to_string(),
        ))
        .unwrap();
        assert_eq!(invalid_start["ok"], false);
        assert_eq!(invalid_start["error"]["code"], "invalid_request");
        assert_eq!(
            invalid_start["error"]["details"],
            "executablePath/workingDirectory"
        );
    }
}
