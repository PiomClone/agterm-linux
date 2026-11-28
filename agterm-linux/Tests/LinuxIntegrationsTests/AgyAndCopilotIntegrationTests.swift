import Foundation
import Testing
import agtermCore
@testable import LinuxIntegrations

@Suite("Linux Agy and Copilot integrations")
struct AgyAndCopilotIntegrationTests {
    @Test("agy is unavailable until ~/.gemini/config exists")
    func absentAgy() throws {
        let fixture = try Fixture()
        try fixture.makeHookResources()

        let status = fixture.service(path: []).status()[.agyHooks]

        #expect(status?.state == .unavailable)
        #expect(status?.detail.contains("No ~/.gemini/config") == true)
    }

    @Test("agy merges hooks into ~/.gemini/config/hooks.json while preserving user hooks")
    func installAndReinstallAgy() throws {
        let fixture = try Fixture()
        try fixture.makeHookResources()
        let configDir = fixture.home.appendingPathComponent(".gemini/config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let hooks = configDir.appendingPathComponent("hooks.json")
        try fixture.write("{\"other-hook\":{\"Stop\":[{\"type\":\"command\",\"command\":\"echo ok\"}]}}\n", to: hooks)
        let service = fixture.service(path: [])
        #expect(service.status()[.agyHooks]?.state == .notInstalled)

        let first = try service.apply(service.planHooks())

        #expect(first.succeeded)
        #expect(service.status()[.agyHooks]?.state == .installed)
        let saved = try String(contentsOf: hooks, encoding: .utf8)
        #expect(saved.contains("other-hook"))
        #expect(saved.contains("agterm-agy-status.sh"))
        #expect(FileManager.default.fileExists(atPath: hooks.path + ".bak"))
        #expect(try !service.planHooks().canApply)
    }

    @Test("agy migrates a cookbook block and refuses a foreign agterm-status hook")
    func agyCookbookAndForeignConflict() throws {
        let fixture = try Fixture()
        try fixture.makeHookResources()
        let configDir = fixture.home.appendingPathComponent(".gemini/config")
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let hooks = configDir.appendingPathComponent("hooks.json")
        let service = fixture.service(path: [])
        #expect(try service.apply(service.planHooks()).succeeded)
        try fixture.write(
            "{\"agterm-status\":{\"Stop\":[{\"type\":\"command\",\"command\":\"$HOME/.config/agterm/agent-status/agy-status-hook.sh stop\"}]}}\n",
            to: hooks
        )
        #expect(service.status()[.agyHooks]?.state == .updateAvailable)
        #expect(try service.apply(service.planHooks()).succeeded)
        #expect(service.status()[.agyHooks]?.state == .installed)

        try fixture.write(
            "{\"agterm-status\":{\"Stop\":[{\"type\":\"command\",\"command\":\"echo custom\"}]}}\n",
            to: hooks
        )
        #expect(service.status()[.agyHooks]?.state == .conflict)
        #expect(try service.planHooks().conflicts.contains { $0.contains("agterm-status") })
    }

    @Test("Copilot installs hooks, cleans up the published cookbook recipe, and respects COPILOT_HOME")
    func copilotInstallCookbookCleanupAndCustomHome() throws {
        let fixture = try Fixture()
        try fixture.makeHookResources()
        let customCopilot = fixture.root.appendingPathComponent("custom-copilot")
        let hooksDir = customCopilot.appendingPathComponent("hooks")
        try FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)

        let cookbookJSON = """
        {
          "version": 1,
          "hooks": {
            "userPromptSubmitted": [{"type":"command","bash":"$HOME/.config/agterm/agent-status/agterm-agent-status.sh active --blink","timeoutSec":5}],
            "postToolUse": [{"type":"command","bash":"$HOME/.config/agterm/agent-status/agterm-agent-status.sh active --blink","timeoutSec":5}],
            "agentStop": [{"type":"command","bash":"$HOME/.config/agterm/agent-status/agterm-agent-status.sh completed --auto-reset","timeoutSec":5}],
            "notification": [{"type":"command","bash":"$HOME/.config/agterm/agent-status/agterm-agent-status.sh blocked","matcher":"permission_prompt","timeoutSec":5}]
          }
        }
        """
        let cookbook = hooksDir.appendingPathComponent(AgentHooksInstall.Copilot.cookbookFileName)
        try fixture.write(cookbookJSON, to: cookbook)

        let service = IntegrationService(environment: IntegrationEnvironment(
            homeDirectory: fixture.home,
            executableURL: fixture.bin.appendingPathComponent("agterm-linux"),
            pathDirectories: [],
            resourceRoot: fixture.resources,
            copilotDirectory: customCopilot.path
        ))
        #expect(service.status()[.copilotHooks]?.state == .notInstalled)

        let result = try service.apply(service.planHooks())

        #expect(result.succeeded)
        #expect(service.status()[.copilotHooks]?.state == .installed)
        let target = hooksDir.appendingPathComponent(AgentHooksInstall.Copilot.fileName)
        #expect(FileManager.default.fileExists(atPath: target.path))
        #expect(!FileManager.default.fileExists(atPath: cookbook.path))
        #expect(FileManager.default.fileExists(atPath: cookbook.path + ".bak"))
        #expect(try !service.planHooks().canApply)
    }

    @Test("Copilot leaves user-owned agterm-status.json untouched")
    func copilotUserOwnedConflict() throws {
        let fixture = try Fixture()
        try fixture.makeHookResources()
        let hooksDir = fixture.home.appendingPathComponent(".copilot/hooks")
        let target = hooksDir.appendingPathComponent(AgentHooksInstall.Copilot.fileName)
        try fixture.write("{\"version\":1,\"hooks\":{\"Stop\":[{\"type\":\"command\",\"bash\":\"echo user\"}]}}\n", to: target)

        let service = fixture.service(path: [])
        #expect(service.status()[.copilotHooks]?.state == .conflict)
        #expect(try service.planHooks().conflicts.contains { $0.contains("agterm-status.json") })
    }
}
