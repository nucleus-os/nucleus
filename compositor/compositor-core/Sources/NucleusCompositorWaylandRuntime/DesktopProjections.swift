internal import NucleusCompositorServer

@MainActor
protocol DesktopEvents: AnyObject {
    func addObserver(_ observer: any DesktopModelObserver)
    func removeObserver(_ observer: any DesktopModelObserver)
}

struct ListedWindow {
    let title: String
    let appId: String
    let parentWindowID: WindowID?
    let currentOutputID: DisplayID?
    let activeMaximized: Bool
    let minimized: Bool
    let activeFullscreen: Bool
}

@MainActor
protocol ToplevelInventory: DesktopEvents {
    func listedWindow(id: WindowID) -> ListedWindow?
}

@MainActor
protocol CaptureSources: DesktopEvents {
    func captureParameters(outputID: DisplayID) -> ScreencopyParams?
    var captureFormats: [RenderDmabufFormat] { get }
    var captureDevice: UInt64 { get }
}

extension NucleusCompositorServer: ToplevelInventory, CaptureSources {
    func listedWindow(id: WindowID) -> ListedWindow? {
        guard let window = window(id: id), window.mapped, window.isManagedAppWindow(),
            window.layerHost == nil
        else { return nil }
        return ListedWindow(
            title: window.title, appId: window.appId,
            parentWindowID: window.parentWindowID, currentOutputID: window.currentOutputID,
            activeMaximized: window.activeMaximized, minimized: window.minimized,
            activeFullscreen: window.activeFullscreen)
    }

    func captureParameters(outputID: DisplayID) -> ScreencopyParams? {
        RenderBridge.screencopyParams(server: self, outputId: outputID)
    }

    var captureFormats: [RenderDmabufFormat] { renderService?.dmabufFormats() ?? [] }
    var captureDevice: UInt64 { renderService?.dmabufMainDevice ?? 0 }
}

enum WorkspaceRequest {
    case activate(space: SpaceID, output: DisplayID)
    case createWorkspace(output: DisplayID)
    case remove(space: SpaceID)
}

/// A request queued by a pager must still name the same workspace and
/// output at commit. A lock acquired after enqueue revokes the batch.
@MainActor
struct WorkspaceProjection {
    private let server: NucleusCompositorServer
    private let gate: SessionLockGate

    init(_ model: RouterModel) {
        server = model.server
        gate = model.sessionLockGate
    }

    func addObserver(_ observer: any DesktopModelObserver) { server.addObserver(observer) }
    func removeObserver(_ observer: any DesktopModelObserver) { server.removeObserver(observer) }
    func space(_ id: SpaceID) -> Space? { server.spaces.spaces.first { $0.id == id } }
    func activeSpace(forDisplay id: DisplayID) -> SpaceID? {
        server.spaces.activeSpace(forDisplay: id)
    }

    func apply(_ requests: [WorkspaceRequest]) {
        guard !gate.isActive() else { return }
        for request in requests {
            let output: DisplayID
            switch request {
            case .activate(let id, let target):
                guard space(id)?.outputID == target,
                    server.spaces.setActiveSpace(id, forDisplay: target)
                else { continue }
                output = target
            case .createWorkspace(let target):
                guard server.layout.display(id: target) != nil,
                    server.spaces.appendWorkspace(onOutput: target) != 0
                else { continue }
                output = target
            case .remove(let id):
                guard let target = space(id)?.outputID, server.spaces.removeSpace(id) else {
                    continue
                }
                output = target
            }
            RenderBridge.requestFrame(server: server, outputId: output)
        }
    }
}
