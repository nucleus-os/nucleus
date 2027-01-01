package import UIKit
import BitmeadowDiagnostics
internal import BitmeadowApp

@MainActor
package protocol UIKitApplication: UIApplicationDelegate {
    var host: UIKitHost? { get }
}

/// Each delegate adopts one connection. A late callback from an older
/// session cannot act on a replacement, even for the same persistent ID.
@MainActor
package final class UIKitSceneDelegate: UIResponder, UIWindowSceneDelegate {
    package var window: UIWindow?
    private var connection: UIKitConnection?
    private weak var attached: UIWindowScene?

    package func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions
    ) {
        guard connection == nil, let scene = scene as? UIWindowScene,
            // UIApplicationMain keeps its delegate alive throughout scene callbacks.
            let app = unsafe UIApplication.shared.delegate as? any UIKitApplication,
            let host = app.host
        else { return }
        do {
            let next = try connect(scene, host: host)
            if let activity = session.stateRestorationActivity {
                restore(activity, into: next)
            }
        } catch {
            BitmeadowLogger(subsystem: "uikit").error("connection failed: \(error)")
        }
    }

    package func connect(_ scene: UIWindowScene, host: UIKitHost) throws -> UIKitConnection {
        guard connection == nil else {
            throw PlatformAppHostError.presentationFailed("session already connected")
        }
        let native = SceneWindow(windowScene: scene)
        let next = try host.connect(native)
        window = native
        attached = scene
        connection = next
        return next
    }

    package func sceneWillEnterForeground(_ scene: UIScene) {
        guard attached === scene else { return }
        connection?.transition(to: .inactive)
    }

    private var activityType: String {
        (Bundle.main.bundleIdentifier ?? "cloud.bitmeadow") + ".document"
    }
    package func stateRestorationActivity(for scene: UIScene) -> NSUserActivity? {
        guard scene === attached, let id = connection?.documentID else { return nil }
        let state = NSUserActivity(activityType: activityType)
        state.isEligibleForHandoff = false
        state.isEligibleForSearch = false
        state.isEligibleForPublicIndexing = false
        state.userInfo = ["document": id.uuidString]
        return state
    }
    package func scene(
        _ scene: UIScene, restoreInteractionStateWith stateRestorationActivity: NSUserActivity
    ) {
        guard scene === attached, let connection else { return }
        restore(stateRestorationActivity, into: connection)
    }
    private func restore(_ activity: NSUserActivity, into connection: UIKitConnection) {
        guard activity.activityType == activityType,
            let raw = activity.userInfo?["document"] as? String,
            let id = UUID(uuidString: raw)
        else { return }
        connection.documentID = id
    }
    package func sceneDidBecomeActive(_ scene: UIScene) {
        if attached === scene { connection?.transition(to: .active) }
    }
    package func sceneWillResignActive(_ scene: UIScene) {
        if attached === scene { connection?.transition(to: .inactive) }
    }
    package func sceneDidEnterBackground(_ scene: UIScene) {
        guard attached === scene else { return }
        connection?.transition(to: .background)
    }
    package func sceneDidDisconnect(_ scene: UIScene) {
        guard attached === scene else { return }
        disconnect()
    }

    package func disconnect() {
        let old = connection
        attached = nil
        connection = nil
        window = nil
        old?.disconnect()
    }
}
