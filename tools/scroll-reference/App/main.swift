// Shows one UIScrollView and writes what it does: every touch it receives and
// its offset on every display refresh, all on the system's uptime clock.
import UIKit

struct Setup {
    let environment = ProcessInfo.processInfo.environment
    func number(_ key: String, _ fallback: Double) -> Double {
        environment[key].flatMap(Double.init) ?? fallback
    }
    var name: String { environment["NAME"] ?? "none" }
}

final class Log {
    static let shared = Log()
    private var lines: [String] = []
    func add(_ line: String) { lines.append(line) }
    func save(_ name: String) {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name + ".csv")
        try! lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

final class RecordingWindow: UIWindow {
    override func sendEvent(_ event: UIEvent) {
        for touch in event.allTouches ?? [] where event.type == .touches {
            for sample in event.coalescedTouches(for: touch) ?? [touch] {
                guard sample.location(in: self).y > 95 else { continue }
                Log.shared.add(
                    "touch,\(sample.timestamp),\(touch.phase.rawValue),\(sample.preciseLocation(in: self).y)"
                )
            }
        }
        super.sendEvent(event)
    }
}

final class Controller: UIViewController, UIScrollViewDelegate {
    let setup = Setup()
    let scroll = UIScrollView()

    override func viewDidLoad() {
        super.viewDidLoad()
        let viewport = setup.number("VIEWPORT", 600)
        let content = setup.number("CONTENT", 6000)
        view.backgroundColor = .darkGray
        scroll.frame = CGRect(x: 0, y: 100, width: view.bounds.width, height: viewport)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.contentSize = CGSize(width: view.bounds.width, height: content)
        scroll.alwaysBounceVertical = setup.number("ALWAYS", 0) == 1
        if setup.number("FAST", 0) == 1 { scroll.decelerationRate = .fast }
        scroll.contentOffset.y = setup.number("OFFSET", 0)
        scroll.delegate = self
        view.addSubview(scroll)
        Log.shared.add(
            "setup,\(viewport),\(content),\(scroll.contentOffset.y),\(scroll.decelerationRate.rawValue),\(view.bounds.height)"
        )
        CADisplayLink(target: self, selector: #selector(tick)).add(to: .main, forMode: .common)
        let ready = UILabel(frame: CGRect(x: 0, y: 60, width: 200, height: 20))
        ready.text = "ready"
        view.addSubview(ready)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [setup] _ in Log.shared.save(setup.name) }
    }

    @objc func tick(_ link: CADisplayLink) {
        Log.shared.add(
            "frame,\(link.timestamp),\(link.targetTimestamp),\(scroll.contentOffset.y),\(scroll.isTracking ? 1 : 0),\(scroll.isDecelerating ? 1 : 0)"
        )
    }
    func scrollViewWillBeginDragging(_ s: UIScrollView) {
        Log.shared.add("begin,\(CACurrentMediaTime()),\(s.contentOffset.y)")
    }
    func scrollViewWillEndDragging(
        _ s: UIScrollView, withVelocity v: CGPoint,
        targetContentOffset t: UnsafeMutablePointer<CGPoint>
    ) {
        Log.shared.add("end,\(CACurrentMediaTime()),\(s.contentOffset.y),\(v.y),\(t.pointee.y)")
    }
    func scrollViewDidEndDecelerating(_ s: UIScrollView) {
        Log.shared.add("rest,\(CACurrentMediaTime()),\(s.contentOffset.y)")
    }
}

final class Delegate: UIResponder, UIApplicationDelegate {
    func application(
        _ a: UIApplication, configurationForConnecting s: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: nil, sessionRole: s.role)
        c.delegateClass = SceneDelegate.self
        return c
    }
}
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ s: UIScene, willConnectTo: UISceneSession, options: UIScene.ConnectionOptions) {
        let w = RecordingWindow(windowScene: s as! UIWindowScene)
        w.isMultipleTouchEnabled = true
        w.rootViewController = Controller()
        w.makeKeyAndVisible()
        window = w
    }
}
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(Delegate.self))
