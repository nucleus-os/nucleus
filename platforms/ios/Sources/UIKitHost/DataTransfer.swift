internal import BitmeadowUI
internal import UIKit
import UniformTypeIdentifiers

@MainActor
final class SystemClipboard: PasteboardAdapter {
    private weak var window: SceneWindow?
    private var closed = false
    private var reads: [ObjectIdentifier: Representation] = [:]
    init(window: SceneWindow?) { self.window = window }

    func readString() async throws(PasteboardFailure) -> String? {
        guard !closed, !Task.isCancelled else { throw .cancelled }
        guard let connection = window?.connection else { throw .cancelled }
        return try await connection.duringPasteRequest {
            () throws(PasteboardFailure) -> String? in
            try await self.readText()
        }
    }

    private func readText() async throws(PasteboardFailure) -> String? {
        guard
            let provider = UIPasteboard.general.itemProviders.first(where: {
                $0.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
            })
        else { return nil }
        do {
            let request = Representation(provider, type: .utf8PlainText)
            let id = ObjectIdentifier(request)
            reads[id] = request
            defer { reads[id] = nil }
            request.start()
            let bytes = try await request.read()
            guard !closed, !Task.isCancelled else { throw PasteboardFailure.cancelled }
            return String(data: bytes, encoding: .utf8)
        } catch {
            if closed || Task.isCancelled { throw .cancelled }
            throw .transport("Clipboard text unavailable")
        }
    }
    func writeString(_ string: String) async throws(PasteboardFailure) {
        guard !closed, !Task.isCancelled else { throw .cancelled }
        UIPasteboard.general.string = string
    }
    func clear() async throws(PasteboardFailure) {
        guard !closed, !Task.isCancelled else { throw .cancelled }
        UIPasteboard.general.items = []
    }
    func shutdown() {
        closed = true
        for request in reads.values { request.cancel() }
        reads.removeAll()
    }
}

@MainActor
private final class Representation {
    let provider: NSItemProvider
    let type: UTType
    private var stream: AsyncThrowingStream<Data, any Error>?
    private var continuation: AsyncThrowingStream<Data, any Error>.Continuation?
    private var progress: Progress?
    init(_ provider: NSItemProvider, type: UTType) { self.provider = provider; self.type = type }
    // UIKit grants access inside performDrop. Start the one selected load
    // synchronously there, then let the retained scene await its bytes.
    func start() {
        guard progress == nil else { return }
        let (stream, result) = AsyncThrowingStream<Data, any Error>.makeStream()
        self.stream = stream
        continuation = result
        progress = provider.loadDataRepresentation(for: type) { data, error in
            if let error { result.finish(throwing: error); return }
            if let data { result.yield(data) }
            result.finish()
        }
    }
    func cancel() {
        continuation?.finish(throwing: CancellationError())
        progress?.cancel()
    }
    func read() async throws -> Data {
        guard let stream, let progress else { throw CocoaError(.fileReadUnknown) }
        return try await withTaskCancellationHandler {
            for try await data in stream { try Task.checkCancellation(); return data }
            try Task.checkCancellation()
            throw CocoaError(.fileReadUnknown)
        } onCancel: {
            progress.cancel()
        }
    }
}

@MainActor
final class SceneTransfer: NSObject, UIDragInteractionDelegate, UIDropInteractionDelegate {
    weak var surface: SceneSurface?
    private var source: DragSessionID?
    private weak var outgoing: (any UIDragSession)?
    private weak var incoming: (any UIDropSession)?
    private var target: DragSessionID?
    private var committing: DragSessionID?
    private var representations: [String: Representation] = [:]
    private var scene: WindowScene? { surface?.connection?.scene }

    private static func type(_ name: String) -> UTType? {
        if name == "text/plain" { return .utf8PlainText }
        guard let type = UTType(mimeType: name), type.isDeclared else { return nil }
        return type
    }
    private static func mime(_ type: UTType) -> String? {
        if type == .utf8PlainText { return "text/plain" }
        return type.preferredMIMEType
    }

    func attach(_ view: SceneSurface) {
        surface = view
        scene?.projectsDrag = { offer in
            offer.allowedOperations.contains(.copy)
                && offer.contentTypes.contains { Self.type($0) != nil }
        }
        let drag = UIDragInteraction(delegate: self)
        drag.isEnabled = true
        view.addInteraction(drag)
        view.addInteraction(UIDropInteraction(delegate: self))
    }
    func detach() {
        clearRepresentations()
        scene?.projectsDrag = nil
        if let id = scene?.platformDragID {
            scene?.completeDrag(sessionID: id, outcome: .cancelled)
        }
        surface = nil
    }
    private func clearRepresentations() {
        for request in representations.values { request.cancel() }
        representations.removeAll()
    }

    private func point(_ session: any UIDragDropSession) -> Point {
        guard let surface else { return .zero }
        let p = session.location(in: surface)
        return Point(x: p.x, y: p.y)
    }

    func offer(at location: Point) -> NSItemProvider? {
        guard let scene, scene.activeDragSession == nil,
            let (view, configuration) = scene.platformDragSource(at: location)
        else { return nil }
        let provider = NSItemProvider()
        var providers: [String: DragSourceConfiguration.PayloadProvider] = [:]
        for (name, load) in configuration.payloadProviders {
            guard let type = Self.type(name) else { continue }
            providers[name] = load
            let limit = configuration.maximumPayloadBytes
            provider.registerDataRepresentation(for: type, visibility: .all) { @Sendable reply in
                // NSItemProvider permits asynchronous completion from any queue.
                // This task owns the only call to the Objective-C reply block.
                nonisolated(unsafe) let complete = reply
                let work = Task { @MainActor in
                    do {
                        let bytes = try await load()
                        try Task.checkCancellation()
                        guard bytes.count <= limit else { throw CocoaError(.fileReadTooLarge) }
                        unsafe complete(Data(bytes), nil)
                    } catch { unsafe complete(nil, error) }
                }
                let progress = Progress(totalUnitCount: 1)
                progress.cancellationHandler = { work.cancel() }
                return progress
            }
        }
        guard !providers.isEmpty else { return nil }
        let copy = DragSourceConfiguration(
            payloadProviders: providers, maximumPayloadBytes: configuration.maximumPayloadBytes,
            completion: configuration.completion)
        guard let id = scene.beginDrag(from: view, source: copy, at: location) else { return nil }
        scene.platformDragID = id
        source = id
        return provider
    }

    func dragInteraction(
        _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
        guard let provider = offer(at: point(session)) else { return [] }
        outgoing = session
        return [UIDragItem(itemProvider: provider)]
    }
    func dragInteraction(
        _ interaction: UIDragInteraction, session: any UIDragSession,
        didEndWith operation: UIDropOperation
    ) {
        guard outgoing === session else { return }
        finishSource(operation == .copy ? .performed(.copy) : .cancelled)
    }
    func finishSource(_ outcome: DragCompletionOutcome) {
        guard let id = source else { return }
        source = nil
        outgoing = nil
        if committing != id { scene?.completeDrag(sessionID: id, outcome: outcome) }
    }

    func accept(_ provider: NSItemProvider, at location: Point) -> Bool {
        guard let scene, scene.activeDragSession == nil, committing == nil else { return false }
        clearRepresentations()
        var providers: [String: DragSourceConfiguration.PayloadProvider] = [:]
        for type in provider.registeredContentTypes {
            guard let name = Self.mime(type) else { continue }
            let request = Representation(provider, type: type)
            representations[name] = request
            providers[name] = {
                let data = try await request.read()
                try Task.checkCancellation()
                guard data.count <= 8 << 20 else { throw CocoaError(.fileReadTooLarge) }
                return Array(data)
            }
        }
        guard !providers.isEmpty,
            let id = scene.beginExternalDrag(
                source: .init(payloadProviders: providers), at: location)
        else { return false }
        scene.platformDragID = id
        target = id
        return true
    }
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
        -> Bool
    {
        session.items.count == 1
            && session.items[0].itemProvider.registeredContentTypes.contains {
                Self.mime($0) != nil
            }
    }
    func dropInteraction(
        _ interaction: UIDropInteraction, sessionDidEnter session: any UIDropSession
    ) {
        guard committing == nil, let item = session.items.first else { return }
        if let outgoing, session.localDragSession === outgoing {
            target = source
        } else if !accept(item.itemProvider, at: point(session)) {
            return
        }
        incoming = session
    }
    func dropInteraction(
        _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
        guard incoming === session, let target, scene?.platformDragID == target,
            scene?.updateDrag(at: point(session))?.operation == .copy
        else { return UIDropProposal(operation: .cancel) }
        return UIDropProposal(operation: .copy)
    }
    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        guard incoming === session else { return }
        _ = perform(at: point(session))
    }
    func perform(at location: Point) -> Task<Bool, Never>? {
        guard let id = target, committing == nil, scene?.platformDragID == id else { return nil }
        guard let proposal = scene?.updateDrag(at: location), proposal.operation == .copy else {
            scene?.completeDrag(sessionID: id, outcome: .rejected)
            clearRepresentations()
            return nil
        }
        representations[proposal.contentType]?.start()
        committing = id
        return Task { @MainActor in
            defer {
                committing = nil
                target = nil
                clearRepresentations()
            }
            guard scene?.platformDragID == id else { return false }
            return await scene?.drop(at: location) == .performed(.copy)
        }
    }
    func dropInteraction(
        _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) { leave(session) }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession)
    { leave(session) }
    private func leave(_ session: any UIDropSession) {
        guard incoming === session, let id = target, committing == nil else { return }
        incoming = nil
        target = nil
        clearRepresentations()
        if source != id { scene?.completeDrag(sessionID: id, outcome: .cancelled) }
    }
}
