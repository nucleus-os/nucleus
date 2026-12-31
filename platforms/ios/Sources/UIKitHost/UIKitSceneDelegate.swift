package import UIKit
import NucleusDiagnostics
internal import NucleusApp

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
            _ = try connect(scene, host: host)
        } catch {
            NucleusLogger(subsystem: "uikit").error("connection failed: \(error)")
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
