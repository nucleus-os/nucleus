import Darwin
import Foundation
import Bitmeadow
import BitmeadowFoundation
import os
import UIKit

@main
private enum Entry {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--idle-uikit") {
            ControlDelegate.main()
        } else {
            MobileClient.main()
        }
    }
}

private final class ControlDelegate: UIResponder, UIApplicationDelegate {
    private var control: UIWindow?

    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        UISceneConfiguration(name: nil, sessionRole: session.role)
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // A restored scene can retain the delegate class from the other mode.
        NotificationCenter.default.addObserver(
            self, selector: #selector(connect), name: UIScene.didActivateNotification, object: nil)
        return true
    }

    @objc private func connect(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene, control == nil else { return }
        print("SDK client UIKit scene active")
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        control = window
        window.makeKeyAndVisible()
        root.view.backgroundColor = UIColor(red: 0.09, green: 0.12, blue: 0.19, alpha: 1)
        let size = min(root.view.bounds.width, root.view.bounds.height) / 3
        let marker = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        marker.center = root.view.center
        root.view.addSubview(marker)
        marker.backgroundColor = UIColor(red: 0.16, green: 0.68, blue: 0.98, alpha: 1)
        compareIdle { green in
            marker.backgroundColor =
                green
                ? UIColor(red: 0.16, green: 0.89, blue: 0.53, alpha: 1)
                : UIColor(red: 0.16, green: 0.68, blue: 0.98, alpha: 1)
        }
    }
}

@MainActor
private func compareIdle(_ update: @escaping @MainActor (Bool) -> Void) {
    let log = OSLog(subsystem: "cloud.bitmeadow.mobileprobe", category: .pointsOfInterest)
    Task {
        try? await Task.sleep(for: .seconds(3))
        let gaps = [50, 125, 250, 500, 1000, 2000]
        for (index, gap) in (gaps + gaps.reversed()).enumerated() {
            try? await Task.sleep(for: .milliseconds(gap))
            os_signpost(.event, log: log, name: "IdleEdit")
            update(index.isMultiple(of: 2))
        }
        print("SDK client completed idle edits")
    }
}

struct MobileClient: App {
    var body: some Scene {
        WindowGroup("SDK client") {
            ClientView()
        }
    }
}

final class ClientView: View {
    private let marker = View()
    private var selected = false
    private var checked = false
    private var request: FrameRequest?

    override init() {
        super.init()
        backgroundColor = Color(0.09, 0.12, 0.19, 1)
        marker.backgroundColor = Color(0.16, 0.68, 0.98, 1)
        addSubview(marker)
    }

    override func layout() {
        let size = min(bounds.width, bounds.height) / 3
        marker.frame = Rect(
            x: (bounds.width - size) / 2, y: (bounds.height - size) / 2,
            width: size, height: size)
        guard size > 0, !checked else { return }
        if CommandLine.arguments.contains("--idle-bitmeadow") {
            checked = true
            compareIdle { [marker] green in
                marker.backgroundColor =
                    green ? Color(0.16, 0.89, 0.53, 1) : Color(0.16, 0.68, 0.98, 1)
            }
            return
        }
        guard CommandLine.arguments.contains("--check-sdk") else { return }
        checked = true
        print("SDK client layout \(bounds.width)x\(bounds.height)")
        #if targetEnvironment(simulator)
        let system = ProcessInfo.processInfo
        let version = system.operatingSystemVersion
        print(system.operatingSystemVersionString)
        print("SDK client passed layout on \(version.majorVersion).\(version.minorVersion)")
        exit(0)
        #else
        var frames = 0
        request = requestFrames { [weak self] _ in
            guard let self else { return }
            frames += 1
            if frames == 1 {
                marker.backgroundColor = Color(0.16, 0.89, 0.53, 1)
            } else if frames == 30 {
                print("SDK client passed frames")
                exit(0)
            }
        }
        #endif
    }

    override func handleEvent(_ event: Event) -> EventHandling {
        if event.type == .touchDown {
            selected.toggle()
            marker.backgroundColor =
                selected ? Color(0.16, 0.89, 0.53, 1) : Color(0.16, 0.68, 0.98, 1)
        }
        return .handled
    }
}
