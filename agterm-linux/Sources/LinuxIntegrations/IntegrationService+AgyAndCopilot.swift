import Foundation
import agtermCore

extension IntegrationService {
    func agyHooksStatus() -> IntegrationItemStatus {
        let configuration = agyConfigurationStatus()
        guard configuration.state != .unavailable else { return configuration }
        return combinedHookStatus(configuration: configuration, assets: hookAssetsStatus(),
                                  shell: shellRCStatus())
    }

    func copilotHooksStatus() -> IntegrationItemStatus {
        let configuration = copilotConfigurationStatus()
        guard configuration.state != .unavailable else { return configuration }
        return combinedHookStatus(configuration: configuration, assets: hookAssetsStatus(),
                                  shell: shellRCStatus())
    }

    private func agyConfigurationStatus() -> IntegrationItemStatus {
        let base = URL(
            fileURLWithPath: AgentHooksInstall.Agy.configDirectory(home: environment.homeDirectory.path),
            isDirectory: true
        )
        let path = base.appendingPathComponent("hooks.json")
        guard FileManager.default.fileExists(atPath: base.path) else {
            return IntegrationItemStatus(
                kind: .agyHooks, state: .unavailable, path: path.path,
                detail: "No ~/.gemini/config directory was detected."
            )
        }
        do {
            let existing = try IntegrationFilesystem.read(path)
            switch AgentHooksInstall.Agy.mergeHooks(existing: existing, scriptDir: environment.hooksDirectory.path) {
            case .unchanged:
                return IntegrationItemStatus(kind: .agyHooks, state: .installed, path: path.path,
                                             detail: "agy hooks are configured.")
            case .merged:
                let state: IntegrationState = hasManagedAgyHook(existing) ? .updateAvailable : .notInstalled
                return IntegrationItemStatus(
                    kind: .agyHooks, state: state, path: path.path,
                    detail: state == .updateAvailable
                        ? "Managed agy hooks can be updated."
                        : "agy hooks are not configured."
                )
            case .userOwned:
                return IntegrationItemStatus(
                    kind: .agyHooks, state: .conflict, path: path.path,
                    detail: "hooks.json already defines its own \"\(AgentHooksInstall.Agy.hookName)\" hook."
                )
            case .unparseable:
                return IntegrationItemStatus(kind: .agyHooks, state: .conflict, path: path.path,
                                             detail: "hooks.json is invalid JSON.")
            }
        } catch {
            return IntegrationItemStatus(kind: .agyHooks, state: .conflict, path: path.path,
                                         detail: "hooks.json could not be read.")
        }
    }

    private func copilotConfigurationStatus() -> IntegrationItemStatus {
        let base = environment.resolvedCopilotDirectory
        let hooksDir = base.appendingPathComponent("hooks", isDirectory: true)
        let path = hooksDir.appendingPathComponent(AgentHooksInstall.Copilot.fileName)
        let displayDir = environment.copilotDirectory ?? "~/.copilot"
        guard FileManager.default.fileExists(atPath: base.path) else {
            return IntegrationItemStatus(
                kind: .copilotHooks, state: .unavailable, path: path.path,
                detail: "No \(displayDir) directory was detected."
            )
        }
        do {
            let existing = try IntegrationFilesystem.read(path)
            switch AgentHooksInstall.Copilot.mergeHooks(existing: existing,
                                                         scriptDir: environment.hooksDirectory.path) {
            case .unchanged:
                return copilotCookbookStatus(hooksDir: hooksDir, mainPath: path)
            case .merged:
                let state: IntegrationState = existing != nil ? .updateAvailable : .notInstalled
                return IntegrationItemStatus(
                    kind: .copilotHooks, state: state, path: path.path,
                    detail: state == .updateAvailable
                        ? "Managed Copilot CLI hooks can be updated."
                        : "Copilot CLI hooks are not configured."
                )
            case .userOwned:
                return IntegrationItemStatus(
                    kind: .copilotHooks, state: .conflict, path: path.path,
                    detail: "\(AgentHooksInstall.Copilot.fileName) holds hooks agterm did not write."
                )
            case .unparseable:
                return IntegrationItemStatus(
                    kind: .copilotHooks, state: .conflict, path: path.path,
                    detail: "\(AgentHooksInstall.Copilot.fileName) is invalid JSON."
                )
            }
        } catch {
            return IntegrationItemStatus(
                kind: .copilotHooks, state: .conflict, path: path.path,
                detail: "\(AgentHooksInstall.Copilot.fileName) could not be read."
            )
        }
    }

    private func copilotCookbookStatus(hooksDir: URL, mainPath: URL) -> IntegrationItemStatus {
        let cookbook = hooksDir.appendingPathComponent(AgentHooksInstall.Copilot.cookbookFileName)
        do {
            if let text = try IntegrationFilesystem.read(cookbook),
               AgentHooksInstall.Copilot.callsAgtermWrapper(text) {
                return IntegrationItemStatus(
                    kind: .copilotHooks, state: .partial, path: mainPath.path,
                    detail: AgentHooksInstall.Copilot.isCookbookFile(text)
                        ? "Duplicate cookbook \(AgentHooksInstall.Copilot.cookbookFileName) should be removed."
                        : "\(AgentHooksInstall.Copilot.cookbookFileName) differs from the published recipe."
                )
            }
            return IntegrationItemStatus(kind: .copilotHooks, state: .installed, path: mainPath.path,
                                         detail: "Copilot CLI hooks are configured.")
        } catch {
            return IntegrationItemStatus(
                kind: .copilotHooks, state: .partial, path: mainPath.path,
                detail: "\(AgentHooksInstall.Copilot.cookbookFileName) could not be read."
            )
        }
    }

    func appendAgyPlan(steps: inout [IntegrationPlanStep], warnings: inout [String],
                       conflicts: inout [String], operations: inout [IntegrationOperation]) {
        let base = URL(
            fileURLWithPath: AgentHooksInstall.Agy.configDirectory(home: environment.homeDirectory.path),
            isDirectory: true
        )
        guard FileManager.default.fileExists(atPath: base.path) else {
            warnings.append("No ~/.gemini/config directory was detected; agy hooks will be skipped.")
            return
        }
        let path = base.appendingPathComponent("hooks.json")
        do {
            let existing = try IntegrationFilesystem.read(path)
            switch AgentHooksInstall.Agy.mergeHooks(existing: existing, scriptDir: environment.hooksDirectory.path) {
            case .merged(let contents):
                let target = IntegrationFilesystem.resolvedWriteTarget(path)
                let backup = existing.map { !$0.isEmpty } ?? false
                operations.append(.writeText(
                    path: path.path, target: target.path, contents: contents, backup: backup,
                    expectedPath: IntegrationFilesystem.fingerprint(path),
                    expectedTarget: IntegrationFilesystem.fingerprint(target),
                    expectedBackup: backup ? backupFingerprint(for: target) : nil
                ))
                if backup {
                    steps.append(IntegrationPlanStep(
                        action: "Backup",
                        path: AgentHooksInstall.backupPath(for: target.path),
                        detail: "Save the existing agy hooks configuration."
                    ))
                }
                steps.append(IntegrationPlanStep(
                    action: existing == nil ? "Create" : "Merge",
                    path: path.path,
                    detail: "Configure Antigravity (agy) lifecycle hooks safely."
                ))
                warnings.append("Restart agy to load updated hooks.")
            case .unchanged:
                break
            case .userOwned:
                conflicts.append(
                    "\(path.path) already defines its own \"\(AgentHooksInstall.Agy.hookName)\" hook."
                )
            case .unparseable:
                conflicts.append("\(path.path) is invalid JSON and will not be changed.")
            }
        } catch {
            conflicts.append("\(path.path) could not be read and will not be changed.")
        }
    }

    func appendCopilotPlan(steps: inout [IntegrationPlanStep], warnings: inout [String],
                           conflicts: inout [String], operations: inout [IntegrationOperation]) {
        let base = environment.resolvedCopilotDirectory
        let displayDir = environment.copilotDirectory ?? "~/.copilot"
        guard FileManager.default.fileExists(atPath: base.path) else {
            warnings.append("No \(displayDir) directory was detected; Copilot CLI hooks will be skipped.")
            return
        }
        let hooksDir = base.appendingPathComponent("hooks", isDirectory: true)
        let path = hooksDir.appendingPathComponent(AgentHooksInstall.Copilot.fileName)
        var shouldCheckCookbook = false
        do {
            let existing = try IntegrationFilesystem.read(path)
            switch AgentHooksInstall.Copilot.mergeHooks(existing: existing,
                                                         scriptDir: environment.hooksDirectory.path) {
            case .merged(let contents):
                shouldCheckCookbook = true
                let target = IntegrationFilesystem.resolvedWriteTarget(path)
                operations.append(.writeText(
                    path: path.path, target: target.path, contents: contents, backup: false,
                    expectedPath: IntegrationFilesystem.fingerprint(path),
                    expectedTarget: IntegrationFilesystem.fingerprint(target),
                    expectedBackup: nil
                ))
                steps.append(IntegrationPlanStep(
                    action: existing == nil ? "Create" : "Update",
                    path: path.path,
                    detail: "Configure Copilot CLI lifecycle hooks."
                ))
                warnings.append("Restart Copilot to load updated hooks.")
            case .unchanged:
                shouldCheckCookbook = true
            case .userOwned:
                conflicts.append("\(path.path) holds hooks agterm did not write and will not be changed.")
            case .unparseable:
                conflicts.append("\(path.path) is invalid JSON and will not be changed.")
            }
        } catch {
            conflicts.append("\(path.path) could not be read and will not be changed.")
        }
        guard shouldCheckCookbook else { return }
        appendCopilotCookbookCleanup(hooksDir: hooksDir, steps: &steps, warnings: &warnings, operations: &operations)
    }

    private func appendCopilotCookbookCleanup(
        hooksDir: URL, steps: inout [IntegrationPlanStep],
        warnings: inout [String], operations: inout [IntegrationOperation]
    ) {
        let cookbook = hooksDir.appendingPathComponent(AgentHooksInstall.Copilot.cookbookFileName)
        let text: String?
        do {
            text = try IntegrationFilesystem.read(cookbook)
        } catch {
            warnings.append("\(cookbook.path) could not be read; remove agterm's hooks from it manually if present.")
            return
        }
        guard let text, AgentHooksInstall.Copilot.callsAgtermWrapper(text) else { return }
        guard AgentHooksInstall.Copilot.isCookbookFile(text) else {
            warnings.append("\(cookbook.path) was left in place because it differs from the published recipe; "
                            + "remove agterm's hooks from it, then restart Copilot.")
            return
        }
        let target = IntegrationFilesystem.resolvedWriteTarget(cookbook)
        operations.append(.backupAndRemove(
            path: cookbook.path, target: target.path,
            expectedPath: IntegrationFilesystem.fingerprint(cookbook),
            expectedTarget: IntegrationFilesystem.fingerprint(target),
            expectedBackup: backupFingerprint(for: target)
        ))
        steps.append(IntegrationPlanStep(
            action: "Backup",
            path: AgentHooksInstall.backupPath(for: target.path),
            detail: "Save the Copilot cookbook hooks recipe before removing the active copy."
        ))
        steps.append(IntegrationPlanStep(
            action: "Remove",
            path: cookbook.path,
            detail: "Prevent duplicate status updates beside \(AgentHooksInstall.Copilot.fileName)."
        ))
    }

    private func hasManagedAgyHook(_ existing: String?) -> Bool {
        guard let existing, let data = existing.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return root[AgentHooksInstall.Agy.hookName] != nil
    }
}
