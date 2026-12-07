import Foundation
import MacIDEACoreContracts

/// Coordinates Web-stack syntax profiles and lexical enrichments across
/// TypeScript, TSX, JavaScript, JSX, and companion declarative HTML/CSS packs.
///
/// The official `WebSupport` bundle owns `languageID == "node"` covering
/// `.ts/.tsx/.mts/.cts/.js/.jsx/.mjs/.cjs`, while HTML (`dev.macidea.plugin.html-support`),
/// CSS/SCSS/SASS/LESS (`dev.macidea.plugin.css-support`), Vue, and Svelte continue to be
/// owned by their dedicated declarative language packs without duplicating plugin IDs or
/// colliding file extensions.
public enum WebSyntaxProfiles {
    public static let delegatedDeclarativeWebPluginIDs: [String: String] = [
        "html": "dev.macidea.plugin.html-support",
        "css": "dev.macidea.plugin.css-support",
        "vue": "dev.macidea.plugin.vue-support",
        "svelte": "dev.macidea.plugin.svelte-support"
    ]

    public static let fileExtensions: [String] = [
        "cjs", "cts", "js", "jsx", "mjs", "mts", "ts", "tsx"
    ]

    public static let keywords: Set<String> = [
        "abstract", "any", "as", "asserts", "async", "await", "bigint", "boolean", "break",
        "case", "catch", "class", "const", "constructor", "continue", "debugger", "declare",
        "default", "delete", "do", "else", "enum", "export", "extends", "false", "finally",
        "for", "from", "function", "get", "if", "implements", "import", "in", "infer",
        "instanceof", "interface", "is", "keyof", "let", "module", "namespace", "never",
        "new", "null", "number", "object", "of", "override", "package", "private",
        "protected", "public", "readonly", "require", "return", "satisfies", "set", "static",
        "string", "super", "switch", "symbol", "this", "throw", "true", "try", "type",
        "typeof", "undefined", "unique", "unknown", "using", "var", "void", "while", "with",
        "yield"
    ]

    public static let builtinTypes: Set<String> = [
        "Array", "ArrayBuffer", "AsyncGenerator", "AsyncIterable", "AsyncIterableIterator",
        "Awaited", "BigInt", "Blob", "Boolean", "Date", "Error", "Event", "Exclude", "Extract",
        "FormData", "Function", "Generator", "Headers", "HTMLElement", "Iterable",
        "IterableIterator", "Map", "NonNullable", "Number", "Object", "Omit", "Parameters",
        "Partial", "Pick", "Promise", "Readonly", "ReadonlyArray", "Record", "RegExp",
        "Request", "Required", "Response", "ReturnType", "Set", "String", "Symbol",
        "TypeError", "Uint8Array", "URL", "URLSearchParams", "WeakMap", "WeakSet",
        "any", "bigint", "boolean", "never", "number", "object", "string", "symbol",
        "unknown", "void"
    ]

    public static let completionKeywords: Set<String> = [
        "abstract", "as", "async", "await", "break", "case", "catch", "class", "const",
        "continue", "declare", "default", "delete", "do", "else", "enum", "export", "extends",
        "false", "finally", "for", "from", "function", "if", "implements", "import", "in",
        "infer", "instanceof", "interface", "is", "keyof", "let", "namespace", "never", "new",
        "null", "of", "override", "private", "protected", "public", "readonly", "return",
        "satisfies", "static", "super", "switch", "this", "throw", "true", "try", "type",
        "typeof", "undefined", "unknown", "void", "while", "yield"
    ]

    /// Primary syntax profile matching `Resources/syntax.json` (`languageID == "node"`).
    public static let node = LanguageSyntaxProfile(
        languageID: webLanguageID,
        displayName: "TypeScript / JavaScript",
        fileExtensions: fileExtensions,
        fileNames: [],
        supportsSlashComments: true,
        supportsBlockComments: true,
        supportsNestedBlockComments: false,
        supportsHashComments: false,
        supportsDashComments: false,
        supportsBacktickMultilineStrings: true,
        backtickAllowsEscape: true,
        supportsTripleQuotedStrings: false,
        supportsRustSyntax: false,
        supportsAtAnnotations: true,
        singleQuoteAllowsEscape: true,
        lineCommentPrefix: "//",
        blockCommentStart: "/*",
        blockCommentEnd: "*/",
        keywords: keywords,
        builtinTypes: builtinTypes,
        completionKeywords: completionKeywords
    )

    /// Lexical enrichment matching `Resources/syntax.json` without mutating the frozen v1
    /// `LanguageSyntaxProfile` binary layout.
    public static let nodeEnrichment = LanguageSyntaxEnrichment(
        directivePrefixes: [
            "/// <reference",
            "// @ts-",
            "'use strict'",
            "\"use strict\"",
            "'use client'",
            "\"use client\"",
            "'use server'",
            "\"use server\""
        ],
        booleanLiterals: ["true", "false"],
        nullLiterals: ["null", "undefined", "NaN", "Infinity"],
        builtinFunctions: [
            "Array", "BigInt", "Boolean", "JSON", "Math", "Number", "Object", "Promise",
            "Proxy", "Reflect", "String", "Symbol", "clearInterval", "clearTimeout",
            "console", "decodeURI", "decodeURIComponent", "describe", "encodeURI",
            "encodeURIComponent", "expect", "fetch", "isFinite", "isNaN", "it",
            "parseFloat", "parseInt", "queueMicrotask", "require", "setInterval",
            "setTimeout", "structuredClone", "test"
        ],
        functionDeclarationKeywords: ["function"],
        typeDeclarationKeywords: ["class", "enum", "interface", "namespace", "type"]
    )
}
