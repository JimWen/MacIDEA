import Foundation
import MacIDEACoreContracts

/// Built-in Web / Node.js / TypeScript diagnostic and formatting action kinds.
public enum WebToolAction: Equatable, Sendable {
    case typeCheck(tsConfigPath: String? = nil)
    case syntaxCheck(relativeFilePath: String)
    case formatCheck(formatter: WebFormatterTool? = nil, paths: [String] = ["."])
    case formatWrite(formatter: WebFormatterTool? = nil, paths: [String] = ["."])
    case lint(formatter: WebFormatterTool? = nil, paths: [String] = ["."])
    case runScript(name: String, arguments: [String] = [])
}

/// Request to construct a deterministic argv plan for a Web diagnostic or formatting tool.
public struct WebToolActionRequest: Equatable, Sendable {
    public let action: WebToolAction
    public let directory: String
    public let packageManager: WebPackageManager
    public let detectedFormatters: [WebFormatterTool]

    public init(
        action: WebToolAction,
        directory: String = ".",
        packageManager: WebPackageManager = .npm,
        detectedFormatters: [WebFormatterTool] = []
    ) {
        self.action = action
        self.directory = directory
        self.packageManager = packageManager
        self.detectedFormatters = detectedFormatters
    }
}

/// Structured diagnostic parsed from `tsc --noEmit` or `node --check` output.
public struct WebParsedDiagnostic: Equatable, Sendable {
    public enum Severity: String, Equatable, Sendable {
        case error
        case warning
    }

    public let filePath: String
    public let line: Int
    public let column: Int
    public let severity: Severity
    public let code: String?
    public let message: String

    public init(
        filePath: String,
        line: Int,
        column: Int,
        severity: Severity,
        code: String?,
        message: String
    ) {
        self.filePath = filePath
        self.line = line
        self.column = column
        self.severity = severity
        self.code = code
        self.message = message
    }
}

/// Errors thrown when a Web project-tool action request is unsupported.
public enum WebToolActionError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedAction(ProjectToolAction)

    public var errorDescription: String? {
        switch self {
        case .unsupportedAction(let action):
            "Web Support does not define a project tool action for \(action.rawValue)."
        }
    }
}

/// Web-specific argv planner and output parser for `tsc --noEmit`, `node --check`,
/// `prettier`, `biome`, `eslint`, and `package.json` scripts.
///
/// Mirrors `GoToolActionCapability`: purely deterministic planning without direct
/// process spawning or shell invocation.
public struct WebToolActionCapability: Sendable {
    public init() {}

    /// Maps host-level `ProjectToolActionRequest` actions onto Web tool task plans.
    public func plan(for request: ProjectToolActionRequest) throws -> ProjectToolTaskPlan {
        switch request.action {
        case .build:
            return try plan(for: WebToolActionRequest(
                action: .typeCheck(),
                directory: request.directory
            ))
        case .test:
            return try plan(for: WebToolActionRequest(
                action: .runScript(name: "test"),
                directory: request.directory
            ))
        case .vet:
            return try plan(for: WebToolActionRequest(
                action: .lint(),
                directory: request.directory
            ))
        case .checkFormatting:
            return try plan(for: WebToolActionRequest(
                action: .formatCheck(),
                directory: request.directory
            ))
        case .moduleTidy, .moduleDownload, .moduleVerify:
            throw WebToolActionError.unsupportedAction(request.action)
        }
    }

    public func plan(for request: WebToolActionRequest) throws -> ProjectToolTaskPlan {
        let directory = try Self.checkedRelativeDirectory(request.directory)

        switch request.action {
        case .typeCheck(let tsConfigPath):
            var tscArgs = ["--noEmit"]
            if let tsConfigPath {
                let checkedConfig = try Self.checkedRelativePath(tsConfigPath)
                tscArgs.append(contentsOf: ["-p", checkedConfig])
            }
            let cmd = request.packageManager.execBinaryCommand("tsc", arguments: tscArgs)
            return ProjectToolTaskPlan(
                title: "TypeScript Check (tsc --noEmit)",
                executable: .companion(cmd.executable),
                arguments: cmd.arguments,
                workingDirectory: directory,
                diagnosticSource: "web-tsc"
            )

        case .syntaxCheck(let relativeFilePath):
            let filePath = try Self.checkedRelativePath(relativeFilePath)
            return ProjectToolTaskPlan(
                title: "Node Syntax Check",
                executable: .companion("node"),
                arguments: ["--check", filePath],
                workingDirectory: directory,
                diagnosticSource: "web-node-check"
            )

        case .formatCheck(let explicitFormatter, let paths):
            let formatter = explicitFormatter ?? request.detectedFormatters.first ?? .prettier
            let checkedPaths = try Self.checkedTargetPaths(paths)
            let cmd = request.packageManager.execBinaryCommand(
                formatter.executableName,
                arguments: formatter.checkArguments(paths: checkedPaths)
            )
            return ProjectToolTaskPlan(
                title: "Check Formatting (\(formatter.rawValue))",
                executable: .companion(cmd.executable),
                arguments: cmd.arguments,
                workingDirectory: directory,
                diagnosticSource: "web-\(formatter.rawValue)"
            )

        case .formatWrite(let explicitFormatter, let paths):
            let formatter = explicitFormatter ?? request.detectedFormatters.first ?? .prettier
            let checkedPaths = try Self.checkedTargetPaths(paths)
            let cmd = request.packageManager.execBinaryCommand(
                formatter.executableName,
                arguments: formatter.formatArguments(paths: checkedPaths)
            )
            return ProjectToolTaskPlan(
                title: "Format (\(formatter.rawValue))",
                executable: .companion(cmd.executable),
                arguments: cmd.arguments,
                workingDirectory: directory,
                diagnosticSource: "web-\(formatter.rawValue)"
            )

        case .lint(let explicitFormatter, let paths):
            let linter = explicitFormatter
                ?? request.detectedFormatters.first(where: { $0 == .eslint || $0 == .biome })
                ?? .eslint
            let checkedPaths = try Self.checkedTargetPaths(paths)
            let args = linter == .biome ? (["lint"] + checkedPaths) : checkedPaths
            let cmd = request.packageManager.execBinaryCommand(linter.executableName, arguments: args)
            return ProjectToolTaskPlan(
                title: "Lint (\(linter.rawValue))",
                executable: .companion(cmd.executable),
                arguments: cmd.arguments,
                workingDirectory: directory,
                diagnosticSource: "web-\(linter.rawValue)"
            )

        case .runScript(let name, let arguments):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.contains("\n"),
                  !trimmed.contains("\r"),
                  !trimmed.contains("\0") else {
                throw LanguageTestExtensionError.invalidTestIdentifier
            }
            return ProjectToolTaskPlan(
                title: "\(request.packageManager.rawValue) run \(trimmed)",
                executable: .companion(request.packageManager.executableName),
                arguments: request.packageManager.runScriptArguments(trimmed, extraArguments: arguments),
                workingDirectory: directory,
                diagnosticSource: "web-script"
            )
        }
    }

    /// Parses standard TypeScript compiler diagnostics (`path(line,col): error TS1234: msg`).
    public static func parseTypeScriptDiagnostics(_ output: String) -> [WebParsedDiagnostic] {
        var diagnostics: [WebParsedDiagnostic] = []
        let lines = output.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")

        for rawLine in lines {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            var searchStart = line.startIndex
            while let closeParen = line[searchStart...].firstIndex(of: ")") {
                let afterClose = line.index(after: closeParen)
                searchStart = afterClose
                guard afterClose < line.endIndex, line[afterClose] == ":" else {
                    continue
                }
                guard let openParen = line[..<closeParen].lastIndex(of: "(") else {
                    continue
                }
                let filePath = String(line[..<openParen]).trimmingCharacters(in: .whitespaces)
                guard !filePath.isEmpty else { continue }
                let coords = line[line.index(after: openParen)..<closeParen].split(separator: ",")
                guard coords.count == 2,
                      let lineNum = Int(coords[0].trimmingCharacters(in: .whitespaces)),
                      let colNum = Int(coords[1].trimmingCharacters(in: .whitespaces)) else {
                    continue
                }
                let body = line[line.index(after: afterClose)...].trimmingCharacters(in: .whitespaces)
                let severity: WebParsedDiagnostic.Severity
                let afterSeverity: Substring
                if body.hasPrefix("error ") {
                    severity = .error
                    afterSeverity = body.dropFirst(6)
                } else if body.hasPrefix("warning ") {
                    severity = .warning
                    afterSeverity = body.dropFirst(8)
                } else {
                    continue
                }
                guard let colonIndex = afterSeverity.firstIndex(of: ":") else { continue }
                let code = String(afterSeverity[..<colonIndex]).trimmingCharacters(in: .whitespaces)
                let message = String(afterSeverity[afterSeverity.index(after: colonIndex)...])
                    .trimmingCharacters(in: .whitespaces)
                guard !message.isEmpty else { continue }
                diagnostics.append(WebParsedDiagnostic(
                    filePath: filePath,
                    line: max(1, lineNum),
                    column: max(1, colNum),
                    severity: severity,
                    code: code.isEmpty ? nil : code,
                    message: message
                ))
                break
            }
        }
        return diagnostics
    }

    private static func checkedRelativeDirectory(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "." { return "." }
        return try checkedRelativePath(trimmed)
    }

    private static func checkedTargetPaths(_ paths: [String]) throws -> [String] {
        let targets = paths.isEmpty ? ["."] : paths
        return try targets.map { path in
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed == "." ? "." : try checkedRelativePath(trimmed)
        }
    }

    private static func checkedRelativePath(_ value: String) throws -> String {
        let path = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.contains(":"),
              !path.contains("\\"),
              !path.contains("\0"),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                  $0.isEmpty || $0 == "." || $0 == ".."
              }) else {
            throw LanguageRunExtensionError.invalidRelativePath
        }
        return path
    }
}
