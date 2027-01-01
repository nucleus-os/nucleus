#if targetEnvironment(simulator)
import BitmeadowUI
import UIKit
import UIKitHost

/// The document survives process exit. Sessions, selection and graphics
/// identities are process-local and must be constructed afresh.
@MainActor
final class SessionCheck {
    private let restoring: Bool
    private let stateFile = URL.documentsDirectory.appending(path: "Scene.plist")
    private func document(_ id: UUID) -> URL {
        URL.documentsDirectory.appending(component: id.uuidString)
    }
    private weak var first: UIKitConnection?
    private var requested = false
    private var checking = false

    init(restoring: Bool) { self.restoring = restoring }

    func active(_ connection: UIKitConnection, host app: MobileProbe) {
        guard !checking else { return }
        if restoring {
            do {
                let state = try PropertyListDecoder().decode(
                    [String: String].self, from: Data(contentsOf: stateFile))
                guard let scene = connection.windowScene,
                    let delegate = scene.delegate as? UIKitSceneDelegate,
                    let type = state["type"]
                else { throw Failure("restoration activity") }
                let activity = NSUserActivity(activityType: type)
                activity.userInfo = ["document": state["document"] as Any]
                delegate.scene(scene, restoreInteractionStateWith: activity)
                guard let id = connection.documentID,
                    let x = Double(try String(contentsOf: document(id), encoding: .utf8)),
                    x == 137, let marker = connection.window.contentView?.subviews.first,
                    marker.frame.x == 40, app.host?.connectionCount == 1
                else { throw Failure("document restoration") }
                marker.frame.x = x
                try checkFrame(connection, step: 1)
                app.report("passed restore document=137")
            } catch { app.report("failed restore \(error)") }
            return
        }
        if !requested {
            requested = true
            first = connection
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(20))
                app.report("failed timeout connected=\(app.host?.connectionCount ?? 0)")
            }
            UIApplication.shared.activateSceneSession(for: .init()) { error in
                app.report("failed requesting scene \(error)")
            }
            return
        }
        guard let first, first !== connection else { return }
        checking = true
        Task { @MainActor in
            do {
                try await exercise(first, connection, app: app)
                app.report("passed sessions cycles=16")
            } catch { app.report("failed sessions \(error)") }
        }
    }

    private func checkFrame(_ connection: UIKitConnection, step: Int) throws {
        let frame = try connection.scene.runFrame(
            FrameTime(
                targetPresentationNanoseconds: UInt64(step) * 16_666_667))
        guard let marker = connection.window.contentView?.subviews.first,
            frame.published.hasVisualContent,
            connection.scene.hitTest(at: Point(x: marker.frame.x + 8, y: 108))?.view === marker
        else { throw Failure("frame \(step)") }
    }

    private func exercise(_ first: UIKitConnection, _ second: UIKitConnection, app: MobileProbe)
        async throws
    {
        guard let host = app.host, host.connectionCount == 2,
            first.scene.uiContext !== second.scene.uiContext, first.id != second.id,
            let primary = first.windowScene, let other = second.windowScene, primary !== other,
            let mark = first.window.contentView?.subviews.first,
            let peer = second.window.contentView?.subviews.first
        else { throw Failure("session isolation") }
        mark.frame.x = 137
        let id = UUID()
        first.documentID = id
        guard let delegate = primary.delegate as? UIKitSceneDelegate,
            let activity = delegate.stateRestorationActivity(for: primary),
            let saved = activity.userInfo?["document"] as? String, saved == id.uuidString,
            activity.userInfo?.count == 1, !activity.isEligibleForHandoff,
            !activity.isEligibleForSearch
        else { throw Failure("private activity") }
        try PropertyListEncoder().encode(["type": activity.activityType, "document": saved]).write(
            to: stateFile)
        let contents = String(mark.frame.x)
        try await first.scene.uiContext.services.pasteboard.writeString(contents)
        guard try await second.scene.uiContext.services.pasteboard.readString() == contents
        else { throw Failure("cross-scene paste") }
        try await second.scene.uiContext.services.pasteboard.clear()
        var received: Data?
        var completed: [DragCompletionOutcome] = []
        mark.setDragSource(
            .init(
                payloadProviders: ["text/plain": { Array(contents.utf8) }],
                completion: { completed.append($0) }))
        peer.setDropDestination(
            .init(
                acceptedContentTypes: ["text/plain"],
                proposal: { _ in
                    .init(contentType: "text/plain", operation: .copy)
                },
                perform: { _, payload in
                    received = Data(payload.data); return true
                }))
        guard let provider = first.surface.dragItem(at: Point(x: 145, y: 108)) else {
            throw Failure(
                "drag offer, hit=\(first.scene.hitTest(at:Point(x:145,y:108))?.view === mark)")
        }
        guard await second.surface.receiveDrop(provider, at: Point(x: 48, y: 108)) else {
            throw Failure(
                "drop delivery types=\(provider.registeredTypeIdentifiers) hit=\(second.scene.hitTest(at:Point(x:48,y:108))?.view === peer)"
            )
        }
        guard let data = received, data == Data(contents.utf8) else {
            throw Failure("payload bytes")
        }
        first.surface.endDrag(.performed(.copy))
        first.surface.endDrag(.cancelled)
        guard completed == [.performed(.copy)] else { throw Failure("source completion") }
        try data.write(to: document(id), options: .atomic)
        let large = URL.temporaryDirectory.appending(component: "large.jpg")
        defer { try? FileManager.default.removeItem(at: large) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: 3072, height: 2048), format: format)
        try renderer.jpegData(withCompressionQuality: 0.9) { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3072, height: 2048))
        }.write(to: large)
        let source = ImageRequestSource.resource(large.path)
        let target = CGSize(width: 192, height: 128)
        guard let reader = UIImage(contentsOfFile: large.path)?.preparingThumbnail(of: target),
            reader.cgImage?.width == 192, reader.cgImage?.height == 128,
            let original = reader.pngData()
        else { throw Failure("large thumbnail") }
        for scene in [first.scene, second.scene] {
            let images = scene.uiContext.imageRequests
            guard case .success(let resolved) = await images.resolve(source),
                resolved.pixelSize == Size(width: 3072, height: 2048),
                images.cachedResolution(for: source) != nil
            else { throw Failure("image resolution") }
        }
        NotificationCenter.default.post(
            name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
        guard reader.pngData() == original,
            UIImage(contentsOfFile: large.path)?.preparingThumbnail(of: target)?.pngData()
                == original
        else { throw Failure("thumbnail after pressure") }
        for scene in [first.scene, second.scene] {
            let images = scene.uiContext.imageRequests
            guard images.cachedResolution(for: source) == nil,
                case .success = await images.resolve(source)
            else { throw Failure("pressure recovery") }
        }
        var callbacks = 0
        let animation = peer.requestFrames { _ in callbacks += 1 }
        defer { animation.cancel() }
        for step in 1...16 {
            let oldBounds = first.window.frame
            second.replaceSurface()
            guard
                let view = other.windows.first(where: { $0.rootViewController != nil })?
                    .rootViewController?.view
            else { throw Failure("missing surface") }
            let size =
                step.isMultiple(of: 2)
                ? CGSize(width: 620, height: 420) : CGSize(width: 420, height: 620)
            view.bounds.size = size
            view.setNeedsLayout()
            view.layoutIfNeeded()
            guard second.window.frame.width == size.width, first.window.frame == oldBounds,
                mark.frame.x == 137
            else { throw Failure("independent layout \(step)") }
            peer.frame.x = Double(step * 5)
            try checkFrame(second, step: step)
            guard callbacks == step else { throw Failure("duplicate frame callback") }
        }
        guard let delegate = other.delegate as? UIKitSceneDelegate else {
            throw Failure("scene delegate")
        }
        delegate.disconnect()
        var last = second.id
        for step in 1...8 {
            weak var released: UIKitConnection?
            weak var root: View?
            do {
                let next = try delegate.connect(other, host: host)
                released = next
                root = next.window.contentView
                guard next.id > last, host.connectionCount == 2 else {
                    throw Failure("reused connection")
                }
                last = next.id
                next.transition(to: .active)
                try checkFrame(next, step: step)
                delegate.disconnect()
            }
            await Task.yield()
            guard released == nil, root == nil, host.connectionCount == 1 else {
                throw Failure(
                    "retained connection \(step), connection=\(released != nil), root=\(root != nil)"
                )
            }
        }
        let finalConnection = try delegate.connect(other, host: host)
        finalConnection.transition(to: .active)
        let session = other.session
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { error in
            app.report("failed discard \(error)")
        }
        for _ in 0..<200 {
            if host.connectionCount == 1 && !UIApplication.shared.openSessions.contains(session) {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard host.connectionCount == 1, finalConnection.scene.activationState == .disconnected,
            !UIApplication.shared.openSessions.contains(session)
        else { throw Failure("discard") }
        second.transition(to: .active)
        guard second.scene.activationState == .disconnected else { throw Failure("revival") }
        try checkFrame(first, step: 17)
    }
}
#endif
