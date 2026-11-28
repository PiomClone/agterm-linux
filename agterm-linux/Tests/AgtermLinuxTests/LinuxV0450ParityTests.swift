import Foundation
import Glibc
import Testing
import agtermCore
@testable import AgtermLinux

@Suite("Linux v0.45.0 parity")
struct LinuxV0450ParityTests {
    @Test("confirmQuit defaults enabled and persists disabled across reloads")
    func confirmQuitPersistence() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("confirm-quit-" + String(UUID().uuidString.prefix(8)))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = SettingsStore(directory: directory)
        #expect(store.load().confirmQuit ?? true)

        var disabled = store.load()
        disabled.confirmQuit = false
        try store.save(disabled)
        #expect(SettingsStore(directory: directory).load().confirmQuit == false)

        var restored = store.load()
        restored.confirmQuit = nil
        try store.save(restored)
        #expect(SettingsStore(directory: directory).load().confirmQuit ?? true)
    }

    @Test("ControlServer routes untargeted session.paste.text without window failure")
    @MainActor
    func controlServerRoutesSessionPasteText() {
        let request = ControlRequest(
            cmd: .sessionPasteText,
            args: ControlArgs(text: "hello", pane: "right")
        )
        switch ControlServer.route(for: request) {
        case .controller:
            break
        case .failure(let message):
            Issue.record("unexpected route failure: \(message)")
        }
    }

    @Test("session paste text validates NUL bytes, pane names, and resolves split/token pane addresses")
    @MainActor
    func sessionPasteAddressAndNulChecks() {
        switch LinuxControlDispatcher.parseSessionPasteText(ControlArgs(text: "")) {
        case .failure(let rejection): #expect(rejection.response.error == "session.paste.text requires text")
        case .success: Issue.record("empty text must fail")
        }
        switch LinuxControlDispatcher.parseSessionPasteText(ControlArgs(text: "bad\u{0}text")) {
        case .failure(let rejection): #expect(rejection.response.error == "text must not contain a NUL byte")
        case .success: Issue.record("NUL byte must fail")
        }
        switch LinuxControlDispatcher.parseSessionPasteText(ControlArgs(text: "ok", pane: "bogus")) {
        case .failure(let rejection): #expect(rejection.response.error == "--pane must be left, right, or scratch")
        case .success: Issue.record("invalid pane must fail")
        }
        switch LinuxControlDispatcher.parseSessionPasteText(ControlArgs(text: "ok\n", pane: "right")) {
        case .success(let parsed):
            #expect(parsed.text == "ok\n")
            #expect(parsed.pane == .right)
        case .failure(let rejection):
            Issue.record("unexpected failure: \(rejection.response.error ?? "")")
        }

        let session = Session(initialCwd: "/tmp")
        #expect(session.paneAddress(token: "missing-token", pane: nil) == .unknownToken("missing-token"))
        #expect(session.paneAddress(token: "missing-token", pane: .right) == .pane(.right))
        #expect(session.paneAddress(token: nil, pane: .left) == .pane(.left))
    }

    @Test("viewer overlays close on Escape only when terminal-backed and topmost")
    @MainActor
    func viewerOverlayEscapeSemantics() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("viewer-esc-" + String(UUID().uuidString.prefix(8)))
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(persistence: PersistenceStore(directory: directory))
        var workspace = Workspace(name: "w")
        let session = Session(initialCwd: "/tmp")
        workspace.sessions = [session]
        store.workspaces = [workspace]
        store.selectSession(session.id)

        let source = HtmlSource.text(path: "/tmp/notes.txt", line: nil)
        #expect(source.kind.isViewer)
        let overlay = HtmlOverlay(source: source)
        let failure = store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil)
        #expect(failure == nil)
        #expect(store.closeViewerOnEscape(overlay.id) == true)
        #expect(session.htmlOverlay == nil)
    }

    @Test("LinuxZmxDaemonForeground.leaders resolves live and stopped daemons without zmx list")
    func leadersScanFindsRealAndStoppedDaemon() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let executable = root.appendingPathComponent("vendor/zmx/zmx")
        #expect(FileManager.default.isExecutableFile(atPath: executable.path))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zl-" + String(UUID().uuidString.prefix(8)))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func invoke(_ arguments: [String]) throws {
            var environment = ProcessInfo.processInfo.environment
            environment["ZMX_DIR"] = directory.path
            environment["ZMX_SESSION"] = nil
            environment["ZMX_SESSION_PREFIX"] = nil
            let descriptor = Glibc.open("/dev/null", O_RDWR | O_CLOEXEC)
            defer { _ = Glibc.close(descriptor) }
            let process = try LinuxChildProcess(argv: [executable.path] + arguments, environment: environment,
                                                input: descriptor, output: descriptor, errors: descriptor)
            let status = process.wait(until: Date().addingTimeInterval(5))
            if status == nil { process.terminate(signal: SIGKILL) }
            #expect(status == 0)
        }

        let daemonName = ZmxSupport.daemonName(for: UUID())
        try invoke(["attach", "--detached", daemonName, "/bin/sh", "-c", "exec sleep 300"])
        defer { try? invoke(["kill", daemonName, "--force"]) }

        let liveLeaders = LinuxZmxDaemonForeground.leaders(directory: directory.path)
        let livePID = try #require(liveLeaders?[daemonName])
        let snapshot = LinuxZmxDaemonForeground.snapshot(directory: directory.path)
        let daemonPID = try #require(snapshot.daemons[daemonName])
        #expect(livePID == snapshot.leader(name: daemonName))

        #expect(kill(daemonPID, SIGSTOP) == 0)
        defer { _ = kill(daemonPID, SIGCONT) }
        let stoppedLeaders = LinuxZmxDaemonForeground.leaders(directory: directory.path)
        #expect(stoppedLeaders?[daemonName] == livePID)
    }
}
