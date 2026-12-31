import Layers
import NucleusGeometry
import NucleusGraphics
import NucleusUI
import SkiaGraphiteBridge
import UIKit

@main
final class MobileProbe: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = ProbeScene.self
        return configuration
    }
}

@MainActor
final class ProbeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    #if !targetEnvironment(simulator)
    private var probe: DeviceProbe?
    #endif

    func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions
    ) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        window.rootViewController = controller
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard let view = window?.rootViewController?.view else { return }
        do {
            try record(view.bounds.size)
            #if targetEnvironment(simulator)
            try checkRaster()
            report("passed recorded=2 presentation=unmeasured")
            #else
            guard probe == nil else { return }
            let probe = try DeviceProbe()
            self.probe = probe
            try probe.show(in: view) { [weak self] in self?.report($0) }
            #endif
        } catch {
            report("failed \(error)")
        }
    }

    func report(_ message: String) {
        print("MobileProbe \(message)")
        unsafe fflush(stdout)
        #if targetEnvironment(simulator)
        exit(message.hasPrefix("passed ") ? 0 : 1)
        #endif
    }

    #if targetEnvironment(simulator)
    /// Verify painting in isolation. A raster surface cannot establish
    /// that an entire scene was composed or presented.
    private func checkRaster() throws {
        let surface = unsafe nucleus.skia.makeRasterSurface(2, 2)
        guard unsafe surface.isValid() else { throw Failure("raster surface") }
        var blue = nucleus.skia.Color()
        blue.b = 1
        blue.a = 1
        unsafe surface.getCanvas().clear(blue)
        var pixels = [UInt8](repeating: 0, count: 16)
        var span = pixels.mutableSpan
        guard unsafe surface.readPixelsRGBA(&span, 8),
            pixels == Array(repeating: [UInt8(0), 0, 255, 255], count: 4).flatMap({ $0 })
        else { throw Failure("raster readback") }
    }
    #endif

    private func record(_ size: CGSize) throws {
        let context = Application.makeInMemoryVisualContext()
        try Application.withContext(context) {
            let bounds = Rect(width: size.width, height: size.height)
            let window = Window(title: "Mobile", frame: bounds)
            let root = View()
            let mark = View()
            mark.backgroundColor = Color(0.2, 0.6, 0.8, 1)
            root.addSubview(mark)
            window.setContentView(root)
            window.orderFront()
            let scene = WindowScene(
                windows: [window], uiContext: window.uiContext, visualContext: context)
            scene.transition(to: .active)
            scene.setFrameRequestHandler {}
            guard let sink = context.commitSink as? InMemoryCommitSink else {
                throw Failure("recording sink")
            }
            for step in 1...2 {
                let before = sink.transactions.count
                mark.frame = Rect(x: Double(step * 40), y: 40, width: 32, height: 32)
                let frame = try scene.runFrame(
                    FrameTime(targetPresentationNanoseconds: UInt64(step) * 16_666_667))
                guard frame.published.hasVisualContent, sink.transactions.count > before,
                    scene.hitTest(at: Point(x: mark.frame.x + 8, y: 48))?.view === mark
                else {
                    throw Failure("scene publication \(step)")
                }
            }
            try scene.disconnect()
        }
    }
}

struct Failure: Error {
    let operation: String
    init(_ operation: String) { self.operation = operation }
}
