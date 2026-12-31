package import UIKit
import NucleusDiagnostics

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

    package func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions
    ) {
        guard connection == nil, let scene = scene as? UIWindowScene,
            // UIApplicationMain keeps its delegate alive throughout scene callbacks.
            let app = unsafe UIApplication.shared.delegate as? any UIKitApplication,
            let host = app.host
        else { return }
        let native = SceneWindow(windowScene: scene)
        do {
            connection = try host.connect(native)
            window = native
        } catch {
            NucleusLogger(subsystem: "uikit").error("connection failed: \(error)")
        }
    }

    package func sceneWillEnterForeground(_ scene: UIScene) {
        connection?.transition(to: .inactive)
    }
    package func sceneDidBecomeActive(_ scene: UIScene) { connection?.transition(to: .active) }
    package func sceneWillResignActive(_ scene: UIScene) { connection?.transition(to: .inactive) }
    package func sceneDidEnterBackground(_ scene: UIScene) {
        connection?.transition(to: .background)
    }
    package func sceneDidDisconnect(_ scene: UIScene) {
        let old = connection
        connection = nil
        window = nil
        old?.disconnect()
    }
}
