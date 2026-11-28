import Foundation
import MacIDEARustCore

/// AskPass reuses the signed application binary and exits before constructing UI state.
@main
enum MacApplicationEntryPoint {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--macidea-git-askpass" {
            let prompt = CommandLine.arguments.dropFirst(2).first ?? "Git authentication"
            exit(prompt.withCString { macidea_bridge_git_askpass($0) })
        }
        // OpenSSH executes SSH_ASKPASS as a path, without shell arguments.
        if ProcessInfo.processInfo.environment["MACIDEA_GIT_ASKPASS_MODE"] == "1", CommandLine.arguments.count == 2 {
            exit(CommandLine.arguments[1].withCString { macidea_bridge_git_askpass($0) })
        }
        MacIDEAApp.main()
    }
}
