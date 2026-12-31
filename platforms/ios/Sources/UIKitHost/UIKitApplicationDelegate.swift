import NucleusDiagnostics
package import NucleusApp
package import UIKit

/// UIApplicationMain constructs the delegate. Hand it the app type once,
/// leaving scene creation to UIKit's connection callbacks.
@MainActor
package final class UIKitApplicationDelegate: UIResponder, UIKitApplication {
    private static var register: ((UIKitHost) throws -> Void)?
    package private(set) var host: UIKitHost?

    package static func launch<A: NucleusApp.App>(_ app: A.Type) {
        register = { try NucleusAppRuntime.register(app, on: $0) }
        main()
    }

    package func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        guard let register = Self.register else { return false }
        Self.register = nil
        do {
            let host = try UIKitHost()
            try register(host)
            #if targetEnvironment(simulator)
            NucleusLogger(subsystem: "uikit").info(
                "Simulator host test only. Metal presentation requires a physical device.")
            host.onActive = { connection in
                connection.window.contentView?.layoutIfNeeded()
            }
            #endif
            self.host = host
            return true
        } catch {
            NucleusLogger(subsystem: "uikit").error("launch failed: \(error)")
            return false
        }
    }

    package func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = UIKitSceneDelegate.self
        return configuration
    }
}
