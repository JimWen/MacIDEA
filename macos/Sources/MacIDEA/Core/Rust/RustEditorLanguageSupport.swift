import Foundation

/// Mirrors the Rust lightweight extractors. External LSP capabilities are
/// negotiated independently, including for files outside these sets.
enum RustEditorLanguageSupport {
    private static let symbols: Set<String> = [
        "go", "rs", "py", "pyi", "pyw", "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs",
        "swift", "kt", "kts", "java"
    ]
    private static let folds = symbols.union([
        "sql", "psql", "mysql", "sqlite", "ddl", "dml", "plsql", "ini", "conf", "cfg", "cnf",
        "properties", "html", "htm", "xhtml", "gohtml", "tmpl", "vue", "svelte", "c", "h", "cc",
        "cpp", "cxx", "hpp", "hh", "m", "mm", "cs", "php", "css", "scss", "less", "json", "jsonc",
        "json5", "arb", "geojson", "yaml", "yml", "xml", "svg", "plist", "xsd", "pom", "wsdl",
        "xsl", "xslt", "xaml", "csproj", "vbproj", "fsproj", "toml", "zig", "dart", "scala"
    ])

    static func supportsSymbols(_ fileName: String) -> Bool {
        symbols.contains(fileName.split(separator: ".").last?.lowercased() ?? "")
    }

    static func supportsFolds(_ fileName: String) -> Bool {
        let name = fileName.lowercased()
        if name == "cargo.lock" || name == ".gitconfig" || name == ".editorconfig" || name == ".env" || name.hasPrefix(".env.") { return true }
        return folds.contains(name.split(separator: ".").last.map(String.init) ?? "")
    }
}
