import AppKit
import Combine
import Darwin
import Foundation
import MacIDEATerminalModule
import SwiftTerm
import Testing
@testable import MacIDEA

@_silgen_name("proc_pidinfo")
private func configurationTestPIDInfo(
    _ pid: pid_t, _ flavor: Int32, _ argument: UInt64,
    _ buffer: UnsafeMutableRawPointer?, _ size: Int32
) -> Int32

@Suite("Native terminal configuration", .serialized)
@MainActor
struct MacTerminalConfigurationTests {
    @Test
    func cursorDefaultsReturnOnRestartAndOptionMetaReachesRealPTY() async throws {
        try await withTerminalFixture { root, transport, session, captureChild in
            let ready = TestGate()
            let metaReceived = TestGate()
            defer { ready.open(); metaReceived.open() }
            var output = ""
            session.onOutput = { text in
                output += text
                if output.contains("MACIDEA_CURSOR_READY") { ready.open() }
                if output.contains("MACIDEA_META_OK") || output.contains("MACIDEA_META_BAD") { metaReceived.open() }
            }
            var display = TerminalDisplayConfiguration()
            display.cursorShape = .underline; display.cursorBlink = false
            session.applyDisplayConfiguration(display)
            var launch = TerminalShellConfiguration()
            launch.shell = .bash; launch.loginShell = false
            launch.arguments = ["--noprofile", "--norc", "-c", #"stty -echo -icanon min 1 time 0; printf '\033[6 qMACIDEA_CURSOR_READY'; IFS= read -r -n 2 key; if [[ "$key" == $'\ex' ]]; then printf 'MACIDEA_META_OK'; else printf 'MACIDEA_META_BAD'; fi; IFS= read -r -n 1 done"#]
            session.start(configuration: launch, context: .init(projectURL: root))
            try captureChild()
            #expect(transport.view.getTerminal().options.cursorStyle == .steadyUnderline)
            try #require(await ready.waitUntilOpen())
            let firstPID = try #require(transport.processID)
            #expect(transport.view.getTerminal().options.cursorStyle == .steadyBar)
            display.copyOnSelect = true; display.scrollSensitivity = 1.5
            session.applyDisplayConfiguration(display)
            #expect(transport.view.getTerminal().options.cursorStyle == .steadyBar)
            let optionX = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 0,
                windowNumber: 0, context: nil, characters: "≈", charactersIgnoringModifiers: "x",
                isARepeat: false, keyCode: 7
            ))
            transport.view.keyDown(with: optionX)
            try #require(await metaReceived.waitUntilOpen())
            #expect(output.contains("MACIDEA_META_OK"))
            session.restart()
            try captureChild()
            #expect(transport.processID != firstPID)
            // Inspect synchronously before the new process can publish output
            // and override the user's default through another DECSCUSR.
            #expect(transport.view.getTerminal().options.cursorStyle == .steadyUnderline)
        }
    }

    @Test
    func typographyKeepsRealPTYAndApplicationArrowInput() async throws {
        try await withTerminalFixture { root, transport, session, captureChild in
            transport.view.setFrameSize(CGSize(width: 800, height: 480))
            let ready = TestGate()
            let modeChecked = TestGate()
            let done = TestGate()
            defer { ready.open(); modeChecked.open(); done.open() }
            var output = ""
            session.onOutput = { text in
                output += text
                if output.contains("MACIDEA_READY") { ready.open() }
                if output.contains("MACIDEA_MODE_OK") { modeChecked.open() }
                if output.contains("MACIDEA_DONE") { done.open() }
            }
            var configuration = TerminalShellConfiguration()
            configuration.shell = .bash
            configuration.loginShell = false
            // The child enables DECCKM, waits for the test's typography update,
            // then checks the emulator's real reply and native Up-arrow bytes.
            let script = #"""
            stty raw -echo
            printf '\033[?1hMACIDEA_READY\n'
            IFS= read -r -n 1 trigger
            printf '\033[?1$p'
            IFS= read -r -d y reply
            if [[ "$reply" == $'\e[?1;1$' ]]; then printf 'MACIDEA_MODE_OK\n'; else printf 'MACIDEA_MODE_BAD\n'; fi
            IFS= read -r -n 3 arrow
            if [[ "$arrow" == $'\eOA' ]]; then printf 'MACIDEA_KEY_OK\n'; else printf 'MACIDEA_KEY_BAD\n'; fi
            printf 'MACIDEA_SIZE:'; stty size
            printf 'MACIDEA_DONE\n'
            IFS= read -r -n 1 finish
            """#
            configuration.arguments = ["--noprofile", "--norc", "-c", script]
            session.start(configuration: configuration, context: .init(projectURL: root))
            try captureChild()
            try #require(await ready.waitUntilOpen())
            let pid = try #require(transport.processID)
            let surface = transport.nativeView
            let emulator = transport.view.getTerminal()
            var display = TerminalDisplayConfiguration()
            display.fontSize = 18; display.lineSpacing = 1.3
            #expect(transport.applyDisplayConfiguration(display).isEmpty)
            #expect(transport.processID == pid)
            let sameSurface = transport.nativeView === surface
            #expect(sameSurface)
            #expect(transport.view.getTerminal() === emulator)
            try transport.send(Data("x".utf8))
            try #require(await modeChecked.waitUntilOpen())
            let arrow = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: 0,
                windowNumber: 0, context: nil, characters: "\u{f700}",
                charactersIgnoringModifiers: "\u{f700}", isARepeat: false, keyCode: 126
            ))
            transport.view.keyDown(with: arrow)
            try #require(await done.waitUntilOpen())
            #expect(output.contains("MACIDEA_KEY_OK"))
            #expect(output.contains("MACIDEA_SIZE:\(emulator.rows) \(emulator.cols)"))
            #expect(transport.processID == pid)
            #expect(session.isRunning)
        }
    }

    @Test
    func realShellReceivesLiteralArgumentsEnvironmentAndWorkingDirectory() async throws {
        try await withTerminalFixture { root, terminal, session, captureChild in
            var configuration = TerminalShellConfiguration()
            configuration.shell = .bash
            configuration.loginShell = false
            configuration.arguments = ["--noprofile", "--norc", "-c",
                "printf 'MACIDEA_CWD:<%s>\\n' \"$PWD\"; printf 'MACIDEA_ARG:<%s>\\n' \"$@\"; printf 'MACIDEA_ENV:<%s>\\nMACIDEA_EMPTY:<%s>\\nMACIDEA_HOME:<%s>\\nMACIDEA_DONE\\n' \"$MACIDEA_TEST_VALUE\" \"${MACIDEA_TEST_EMPTY+x}\" \"${HOME+x}\"",
                "fixture", "a b", "", "$(literal)", "-l"]
            configuration.environment = [.init(name: "MACIDEA_TEST_VALUE", value: "literal=$x `value`"),
                                         .init(name: "MACIDEA_TEST_EMPTY", value: ""), .init(name: "HOME", value: nil)]
            let outputReady = TestGate()
            let exited = TestGate()
            var output = ""
            session.onOutput = { text in
                output += text
                if output.contains("MACIDEA_DONE") { outputReady.open() }
            }
            let observation = session.$lastExitCode.sink { if $0 != nil { exited.open() } }
            defer { observation.cancel(); outputReady.open(); exited.open() }
            session.start(configuration: configuration, context: .init(projectURL: root))
            try captureChild()
            #expect(await outputReady.waitUntilOpen())
            #expect(await exited.waitUntilOpen())
            let normalized = output.replacingOccurrences(of: "\r\n", with: "\n")
            let cwdLine = try #require(normalized.split(separator: "\n").first { $0.hasPrefix("MACIDEA_CWD:<") })
            let actualDirectory = String(cwdLine.dropFirst("MACIDEA_CWD:<".count).dropLast())
            // macOS may spell the same directory with /var or /private/var.
            // Compare filesystem identity instead of Foundation's path spelling.
            let actual = try FileManager.default.attributesOfItem(atPath: actualDirectory)
            let expected = try FileManager.default.attributesOfItem(atPath: root.path)
            #expect(actual[.systemNumber] as? NSNumber == expected[.systemNumber] as? NSNumber)
            #expect(actual[.systemFileNumber] as? NSNumber == expected[.systemFileNumber] as? NSNumber)
            #expect(normalized.contains("MACIDEA_ARG:<a b>\nMACIDEA_ARG:<>\nMACIDEA_ARG:<$(literal)>\nMACIDEA_ARG:<-l>\n"))
            #expect(normalized.contains("MACIDEA_ENV:<literal=$x `value`>\nMACIDEA_EMPTY:<x>\nMACIDEA_HOME:<>\n"))
            #expect(session.lastExitCode == 0)
            #expect(session.lastError == nil)
            #expect(!session.isRunning)
        }
    }

    @Test
    func badInterpreterProducesNormalizedExitAndVisibleRetryError() async throws {
        try await withTerminalFixture { root, terminal, session, captureChild in
            let executable = root.appendingPathComponent("bad-interpreter")
            try Data("#!/nonexistent-macidea-fixture/interpreter\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            var configuration = TerminalShellConfiguration()
            configuration.shell = .custom
            configuration.customProgram = executable.path
            configuration.loginShell = false
            let exited = TestGate()
            let observation = session.$lastExitCode.sink { if $0 != nil { exited.open() } }
            defer { observation.cancel(); exited.open() }
            session.start(configuration: configuration, context: .init(projectURL: root))
            try captureChild()
            #expect(await exited.waitUntilOpen())
            #expect(session.lastExitCode == 127)
            #expect(session.lastError?.contains("127") == true)
            #expect(!session.isReady)
        }
    }

    @Test(arguments: [Int32(42), 128 + SIGTERM])
    func realPTYReportsTheShellExitOrSignal(_ expected: Int32) async throws {
        try await withTerminalFixture { root, _, session, captureChild in
            var configuration = TerminalShellConfiguration()
            configuration.shell = .bash
            configuration.loginShell = false
            configuration.arguments = ["--noprofile", "--norc", "-c",
                                       expected == 42 ? "exit 42" : "kill -TERM $$"]
            let exited = TestGate()
            session.onEnded = { _ in exited.open() }
            defer { session.onEnded = nil; exited.open() }
            session.start(configuration: configuration, context: .init(projectURL: root))
            try captureChild()
            try #require(await exited.waitUntilOpen())
            #expect(session.lastExitCode == expected)
        }
    }

    @Test(arguments: [false, true])
    func reapsBeforeExitDeliveryOnRestart(explicitStop: Bool) async throws {
        // Keep the exit source pending through both stop and replacement.
        let delivery = DispatchQueue(label: "terminal.exit-delivery", target: .main)
        let delegate = TerminalExitRecorder()
        let process = LocalProcess(delegate: delegate, dispatchQueue: delivery)
        delivery.suspend()
        var suspended = true
        defer {
            if suspended { delivery.resume() }
            process.terminate()
            delegate.ready.open()
            delegate.exited.open()
        }
        if explicitStop {
            process.startProcess(executable: "/bin/cat")
        } else {
            process.startProcess(executable: "/bin/sh", args: ["-c", "exit 31"])
        }
        let old = try #require(MacTerminalProcessIdentity.ownedChildIncludingZombie(process.shellPid))
        if explicitStop {
            process.terminate()
            process.terminate()
            #expect(process.shellPid == 0)
        } else {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while process.running, ContinuousClock.now < deadline { await Task.yield() }
            try #require(!process.running, "The first PTY did not reach EOF")
        }
        process.startProcess(executable: "/bin/sh", args: ["-c", "printf ready; read line; exit 42"])
        let replacement = try #require(MacTerminalProcessIdentity.ownedChildIncludingZombie(process.shellPid))
        #expect(replacement != old)
        await old.expectReaped()
        delivery.resume()
        suspended = false
        try #require(await delegate.ready.waitUntilOpen())
        try #require(process.running && process.childfd >= 0)
        #expect(process.shellPid == replacement.pid)
        process.send(data: [0x0a])
        #expect(await delegate.exited.waitUntilOpen())
        #expect(delegate.statuses == [42 << 8])
        #expect(process.shellPid == 0)
        await replacement.expectReaped()
    }

    @Test
    func nativePreparationResolvesRelativePathEntriesAndRejectsDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("fixture-shell"), withDestinationURL: URL(fileURLWithPath: "/bin/bash"))
        let terminal = MacTerminalTransport()
        let path = try terminal.resolveExecutablePath("fixture-shell", workingDirectory: root.path, environment: ["PATH": ":bin"])
        #expect(path == bin.appendingPathComponent("fixture-shell").path)
        #expect(throws: (any Error).self) { try terminal.resolveExecutablePath(bin.path, workingDirectory: root.path, environment: [:]) }
        var configuration = TerminalShellConfiguration()
        configuration.workingDirectory = .custom
        configuration.customDirectory = "missing"
        #expect(throws: (any Error).self) { try terminal.prepareShellLaunch(configuration, context: .init(projectURL: root)) }
        if geteuid() != 0 {
            let inaccessible = root.appendingPathComponent("no-search")
            try FileManager.default.createDirectory(at: inaccessible, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: inaccessible.path)
            defer { _ = chmod(inaccessible.path, 0o700) }
            #expect(access(inaccessible.path, X_OK) != 0)
            configuration.customDirectory = inaccessible.path
            #expect(throws: (any Error).self) { try terminal.prepareShellLaunch(configuration, context: .init(projectURL: root)) }
        }
        #expect(MacTerminalProcessConnection.exitCode(fromWaitStatus: 42 << 8) == 42)
        #expect(MacTerminalProcessConnection.exitCode(fromWaitStatus: SIGTERM) == 128 + SIGTERM)
    }

    private func withTerminalFixture(
        _ operation: @MainActor (URL, MacTerminalTransport, TerminalSession, @MainActor () throws -> Void) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("terminal settings \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let terminal = MacTerminalTransport()
        let session = TerminalSession(transport: terminal)
        var children: [MacTerminalProcessIdentity] = []
        // Freeze ownership immediately after start, before the first await can
        // deliver exit/reap callbacks. Never adopt an identity during cleanup.
        let captureChild: @MainActor () throws -> Void = {
            let pid = try #require(terminal.processID)
            let identity = try #require(MacTerminalProcessIdentity.ownedChildIncludingZombie(pid))
            if !children.contains(where: { $0 == identity }) { children.append(identity) }
        }
        do { try await operation(root, terminal, session, captureChild) }
        catch { await cleanUp(children, session: session); throw error }
        await cleanUp(children, session: session)
    }

    private func cleanUp(_ identities: [MacTerminalProcessIdentity], session: TerminalSession) async {
        session.stop()
        for identity in identities { identity.signal(SIGKILL, in: identity.pid) }
        for identity in identities { await identity.expectReaped() }
        #expect(await MacTerminalProcessSession.waitForPendingStops())
    }
}

@MainActor
private final class TerminalExitRecorder: @preconcurrency LocalProcessDelegate {
    let ready = TestGate()
    let exited = TestGate()
    var statuses: [Int32?] = []
    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        statuses.append(exitCode)
        exited.open()
    }
    func dataReceived(slice: ArraySlice<UInt8>) { ready.open() }
    func getWindowSize() -> winsize { winsize() }
}

extension MacTerminalProcessIdentity {
    // Argument 1 includes zombies. Inspect ownership without consuming the exit.
    static func ownedChildIncludingZombie(_ pid: pid_t) -> Self? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard pid > 0, configurationTestPIDInfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size,
              info.pbi_ppid == UInt32(getpid()) else { return nil }
        return Self(pid: pid, startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
    }

    func expectReaped() async {
        // Stopped launches suppress callbacks. A second waiter would race SwiftTerm
        // and hide the very zombie this check is meant to detect.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while Self.ownedChildIncludingZombie(pid) == self {
            guard ContinuousClock.now < deadline else {
                Issue.record("Terminal child \(pid) was not reaped")
                signal(SIGKILL, in: pid)
                if Self.ownedChildIncludingZombie(pid) == self {
                    _ = Darwin.waitpid(pid, nil, WNOHANG)
                }
                return
            }
            await Task.yield()
        }
    }
}
