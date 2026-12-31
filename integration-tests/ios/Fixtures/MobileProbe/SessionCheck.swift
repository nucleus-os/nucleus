#if targetEnvironment(simulator)
import NucleusUI
import UIKit
import UIKitHost

/// The document survives process exit. Sessions, selection and graphics
/// identities are process-local and must be constructed afresh.
@MainActor
final class SessionCheck {
    private let restoring: Bool
    private let document = URL.documentsDirectory.appending(path: "Marker.txt")
    private weak var first: UIKitConnection?
    private var requested = false
    private var checking = false

    init(restoring: Bool) { self.restoring = restoring }

    func active(_ connection: UIKitConnection, host app: MobileProbe) {
        guard !checking else { return }
        if restoring {
            do {
                guard let x = Double(try String(contentsOf: document, encoding: .utf8)),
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
        try String(mark.frame.x).write(to: document, atomically: true, encoding: .utf8)
        let source = ImageRequestSource.resource(
            "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==")
        for scene in [first.scene, second.scene] {
            let images = scene.uiContext.imageRequests
            guard case .success = await images.resolve(source),
                images.cachedResolution(for: source) != nil
            else { throw Failure("image resolution") }
        }
        NotificationCenter.default.post(
            name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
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
