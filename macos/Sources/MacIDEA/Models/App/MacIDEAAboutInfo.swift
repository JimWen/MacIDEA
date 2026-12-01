import Foundation

extension Notification.Name {
    static let macideaShowAboutWindow = Notification.Name("MacIDEAShowAboutWindow")
}

/// Pure Foundation value model describing MacIDEA's version, release date,
/// build timestamp, Git commit, and runtime metadata for the About window.
struct MacIDEAAboutInfo: Equatable, Sendable {
    let appName: String
    let version: String
    let buildNumber: String
    let releaseDate: String?
    let buildTimestampRaw: String?
    let formattedBuildTimestamp: String?
    let gitRevision: String?
    let isDirtyBuild: Bool
    let architecture: String
    let macOSVersion: String
    let homepageURL: URL
    let releaseNotesURL: URL

    static var current: Self {
        Self(
            info: Bundle.main.infoDictionary ?? [:],
            operatingSystemVersion: ProcessInfo.processInfo.operatingSystemVersionString
        )
    }

    init(
        info: [String: Any],
        operatingSystemVersion: String,
        architecture: String = Self.currentArchitecture,
        timeZone: TimeZone = .current
    ) {
        let rawName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? "MacIDEA"
        appName = rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "MacIDEA"
            : rawName

        let rawVersion = (info["CFBundleShortVersionString"] as? String ?? "0.0.0")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        version = rawVersion.isEmpty ? "0.0.0" : rawVersion

        let rawBuild = (info["CFBundleVersion"] as? String ?? "0")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        buildNumber = rawBuild.isEmpty ? "0" : rawBuild

        let rawTimestamp = (info["MacIDEABuildTimestamp"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        buildTimestampRaw = (rawTimestamp?.isEmpty == false) ? rawTimestamp : nil
        formattedBuildTimestamp = buildTimestampRaw.flatMap {
            Self.formatTimestamp($0, timeZone: timeZone)
        }

        let explicitReleaseDate = (info["MacIDEAReleaseDate"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicitReleaseDate, !explicitReleaseDate.isEmpty {
            releaseDate = explicitReleaseDate
        } else if let buildTimestampRaw, buildTimestampRaw.count >= 10 {
            releaseDate = String(buildTimestampRaw.prefix(10))
        } else {
            releaseDate = nil
        }

        let rawRevision = (info["MacIDEABuildGitRevision"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawRevision, !rawRevision.isEmpty, rawRevision.lowercased() != "unknown" {
            gitRevision = String(rawRevision.prefix(12))
        } else {
            gitRevision = nil
        }

        if let dirtyBool = info["MacIDEABuildGitDirty"] as? Bool {
            isDirtyBuild = dirtyBool
        } else if let dirtyString = info["MacIDEABuildGitDirty"] as? String {
            isDirtyBuild = dirtyString.lowercased() == "true"
        } else {
            isDirtyBuild = false
        }

        self.architecture = architecture
        macOSVersion = operatingSystemVersion
        homepageURL = URL(string: "https://github.com/JimWen/MacIDEA")!
        if Self.isSemanticVersion(version),
           let taggedURL = URL(string: "https://github.com/JimWen/MacIDEA/releases/tag/v\(version)") {
            releaseNotesURL = taggedURL
        } else {
            releaseNotesURL = URL(string: "https://github.com/JimWen/MacIDEA/releases")!
        }
    }

    var commitSummary: String? {
        guard let gitRevision else { return nil }
        return isDirtyBuild ? "\(gitRevision) (dirty)" : gitRevision
    }

    var copyableSummary: String {
        var lines = ["\(appName) \(version) (Build \(buildNumber))"]
        if let releaseDate {
            lines.append("Release Date: \(releaseDate)")
        }
        if let formattedBuildTimestamp {
            lines.append("Built: \(formattedBuildTimestamp)")
        } else if let buildTimestampRaw {
            lines.append("Built: \(buildTimestampRaw)")
        }
        if let commitSummary {
            lines.append("Commit: \(commitSummary)")
        }
        lines.append("Runtime: macOS \(macOSVersion) (\(architecture))")
        return lines.joined(separator: "\n")
    }

    static var currentArchitecture: String {
        #if arch(arm64)
        return "Apple Silicon (arm64)"
        #elseif arch(x86_64)
        return "Intel (x86_64)"
        #else
        return "macOS"
        #endif
    }

    static func formatTimestamp(_ iso8601: String, timeZone: TimeZone = .current) -> String? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]

        guard let date = withFractional.date(from: iso8601) ?? standard.date(from: iso8601) else {
            return nil
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm zzz"
        return formatter.string(from: date)
    }

    private static func isSemanticVersion(_ candidate: String) -> Bool {
        let parts = candidate.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }
}
