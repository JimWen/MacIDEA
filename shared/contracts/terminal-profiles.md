# Terminal shell discovery and selection

The macOS platform adapter owns shell discovery, executable paths, environment
setup, and PTY startup. The portable scenarios are recorded in
[`shell-selection-v1.json`](../fixtures/terminal/shell-selection-v1.json).
Discovery does not execute a shell, source a user profile, or create a terminal
session.

The terminal exposes detected shells in the menu beside the terminal's New
button. Selecting a shell creates and activates a new session in the current
workspace. Existing sessions keep their selected shell and continue running.
The New button uses the saved default; changing that default affects subsequent
sessions only. A Detect Installed Shells action refreshes the catalog without
creating or restarting sessions.

Missing installations and failed discovery do not erase saved preferences.
The last successful catalog remains visible after a refresh failure. A saved
shell selection keeps its identity until the user explicitly changes it; the
native launcher reports an unavailable shell rather than selecting a different
shell family. Paths remain native preference data, not portable workspace IDs.

macOS discovers executable files from the login-shell environment, `/etc/shells`,
PATH, and standard system/package-manager locations. Different installations of
the same shell remain selectable by path. The catalog recognizes zsh, bash,
fish, Nushell, PowerShell, sh, dash, ksh, tcsh, csh, and other registered login
shells. Existing `system`, `zsh`, and `bash` preferences remain compatible.

External terminal applications such as iTerm or Terminal.app are not shell
profiles: sessions are hosted inside MacIDEA's native SwiftTerm terminal surface.
