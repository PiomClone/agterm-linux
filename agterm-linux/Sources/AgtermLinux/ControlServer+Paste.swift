import Foundation
import agtermCore

extension ControlServer {
    /// The socket worker waits for the real copy and insert; GTK remains free to service the clipboard and SSH.
    func performPasteRequest(_ request: ControlRequest) -> ControlResponse {
        let box = LinuxRemoteCompanionBox(), ready = DispatchSemaphore(value: 0)
        runOnMain { MainActor.assumeIsolated {
            let finish: @MainActor (ControlResponse) -> Void = { response in box.response = response; ready.signal() }
            switch Self.route(for: request) {
            case .failure(let reason): finish(ControlResponse(ok: false, error: reason))
            case .controller(nil): finish(ControlResponse(ok: false, error: "no controller"))
            case .controller(let controller?):
                let pane = request.args?.pane.flatMap(StatusPane.init(controlName:))
                if let raw = request.args?.pane, pane == nil {
                    return finish(controller.err("invalid pane: \(raw)"))
                }
                switch controller.pasteSurface(request.target, pane: pane) {
                case .failure(let response): finish(response)
                case .success(let surface):
                    surface.pasteClipboard { reason in
                        finish(reason.map(controller.err) ?? controller.ok(surface.sessionID))
                    }
                }
            }
        } }
        ready.wait()
        return box.response
    }
}

@MainActor
extension AppController {
    enum PasteSurface {
        case success(GhosttySurface)
        case failure(ControlResponse)
    }
    func pasteSurface(_ target: String?, pane requested: StatusPane?, paneID: String? = nil) -> PasteSurface {
        switch resolveSessionResponse(target) {
        case .failure(let response): return .failure(response)
        case .success(let id):
            guard let session = store.session(withID: id) else { return .failure(err("session not realized")) }
            let pane: StatusPane?
            switch session.paneAddress(token: paneID, pane: requested) {
            case .unknownToken(let token): return .failure(err("unknown pane id: \(token)"))
            case .pane(let resolved): pane = resolved
            }
            let matchedToken = paneID.map { session.paneRole(forToken: $0) != nil } ?? false
            let surface: GhosttySurface?
            switch pane {
            case nil:
                surface = matchedToken ? surfaces[id] : focusedSurface(for: id)
            case .left:
                surface = surfaces[id]
            case .right:
                guard session.splitSurface != nil else {
                    return .failure(err(session.hasSplit ? "session not realized" : "session has no split pane"))
                }
                surface = splitSurfaces[id]
            case .scratch:
                guard session.scratchSurface != nil else { return .failure(err("session has no scratch terminal")) }
                surface = scratchSurfaces[id]
            }
            guard let surface else { return .failure(err("session not realized")) }
            if let refusal = coveredPaneRefusal(surface) { return .failure(refusal) }
            surface.expediteSpawn()
            guard surface.isRealized else { return .failure(err("session not realized")) }
            return .success(surface)
        }
    }
}
