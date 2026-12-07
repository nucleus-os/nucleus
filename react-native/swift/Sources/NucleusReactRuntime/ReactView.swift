import Foundation
public import NucleusUI
import NucleusAppHostProtocols
import NucleusDiagnostics
import NucleusReactRuntimeCxx

/// A view that runs a React Native application.
///
/// The view loads `bundle` into its own JavaScript runtime and runs the
/// component the application registered with `AppRegistry` as `moduleName`,
/// laying it out to the view's bounds. Place it in any scene as any other
/// view; input over it reaches the application's components, and React
/// Native's animations run on the frames of the view's context.
///
/// ```swift
/// let view = ReactView(bundle: .resource("main")!, moduleName: "App")
/// window.contentView = view
/// ```
///
/// From a development server, the view keeps the application current while
/// it runs: Fast Refresh applies each saved change in place, LogBox shows
/// errors and warnings over the application, and Command-R or Control-R, the
/// server's `r` key, and `DevSettings.reload()` load the application again. A
/// bundle the server cannot build shows the server's error until the next
/// reload.
@MainActor
public final class ReactView: View {
    /// Where the application's JavaScript comes from.
    public let bundle: ReactBundle
    /// The `AppRegistry` name of the component the view runs.
    public let moduleName: String

    private lazy var handle = ReactViewHandle(self)
    private var instance: ReactApplicationInstance?
    private var loadTask: Task<Void, Never>?
    private var packager: ReactPackagerConnection?
    private let banner = ReactDevelopmentBanner()
    private var loadError: ReactLoadErrorView?

    /// Creates a view that loads `bundle` and runs `moduleName`.
    public init(bundle: ReactBundle, moduleName: String) {
        self.bundle = bundle
        self.moduleName = moduleName
        super.init()
        clipsToBounds = true
        if case .developmentServer(let server) = bundle.source {
            let packager = ReactPackagerConnection(url: server.messageURL) { [weak self] event in
                switch event {
                case .reload, .reconnected:
                    self?.reload()
                }
            }
            self.packager = packager
            packager.start()
        }
        load()
    }

    isolated deinit {
        loadTask?.cancel()
        packager?.stop()
        instance?.shutDown()
    }

    /// Loads the application again in a new runtime, discarding its state.
    public func reload() {
        load()
    }

    public override func layout() {
        super.layout()
        instance?.layout(in: bounds, scale: surfaceScale)
        loadError?.frame = bounds
        banner.frame = Rect(x: 0, y: 0, width: bounds.size.width, height: 28)
    }

    public override func viewDidChangeBackingScaleFactor() {
        super.viewDidChangeBackingScaleFactor()
        instance?.layout(in: bounds, scale: surfaceScale)
    }

    /// The scale of the surface the view's window presents on.
    private var surfaceScale: BackingScaleFactor {
        window?.surfaceAssociation?.transform.backingScaleFactor ?? .one
    }

    public override func handleEvent(_ event: Event) -> EventHandling {
        if bundle.isDevelopment, Self.isReloadShortcut(event) {
            reload()
            return .handled
        }
        return super.handleEvent(event)
    }

    /// A development view takes focus so its reload shortcut reaches it
    /// when no component inside it has focus.
    public override var acceptsFirstResponder: Bool { bundle.isDevelopment }

    public override var drawsFocusRing: Bool { false }

    /// Command-R or Control-R. NucleusUI names no letter keys, so this reads
    /// the text the key produced: `r`, or the control character Control-R
    /// produces where the platform composes one.
    private static func isReloadShortcut(_ event: Event) -> Bool {
        guard event.type == .keyDown, !event.isARepeat,
            !event.modifierFlags.intersection([.command, .control]).isEmpty,
            event.modifierFlags.intersection([.shift, .option]).isEmpty,
            let characters = event.characters
        else { return false }
        return characters.lowercased() == "r" || characters == "\u{12}"
    }

    private func load() {
        loadTask?.cancel()
        loadTask = nil
        instance?.shutDown()
        instance = nil
        loadError?.removeFromSuperview()
        loadError = nil

        switch bundle.source {
        case .bytecode(let url):
            start { instance in try instance.runtime.evaluateBytecode(at: url.path) }
        case .developmentServer(let server):
            showBanner("Loading from \(server.host):\(server.port)…")
            loadTask = Task { [weak self] in
                do {
                    let handle = self?.handle
                    let source = try await server.fetchBundle { done, total in
                        guard total > 0 else { return }
                        let percent = Int(Double(done) / Double(total) * 100)
                        Task { @MainActor in
                            handle?.view?.showBanner("Bundling \(percent)%")
                        }
                    }
                    guard let self, !Task.isCancelled else { return }
                    self.hideBanner()
                    self.start { instance in
                        try instance.runtime.evaluateJavaScriptSource(
                            source, sourceUrl: server.bundleURL.absoluteString)
                        try instance.runtime.callFunctionOnModule(
                            "HMRClient",
                            method: "setup",
                            argumentsJSON: server.hotModuleReplacementSetupArguments)
                    }
                } catch is CancellationError {
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.hideBanner()
                    self.showLoadError(error)
                }
            }
        }
    }

    /// Creates the runtime, evaluates the bundle with `evaluate`, and runs the
    /// application's surface.
    private func start(_ evaluate: (ReactApplicationInstance) throws -> Void) {
        // Loads finish on later main-actor turns, outside the scope the view
        // was constructed in; what they create belongs to the view's context.
        uiContext.construct { startInContext(evaluate) }
    }

    private func startInContext(_ evaluate: (ReactApplicationInstance) throws -> Void) {
        do {
            let handle = handle
            let server: ReactDevelopmentServer? =
                if case .developmentServer(let server) = bundle.source { server } else { nil }
            let instance = try ReactApplicationInstance(
                owner: self,
                development: bundle.isDevelopment,
                log: ReactJavaScriptLogger(moduleName: moduleName, server: server)
            ) { request in
                handle.view?.handle(request)
            }
            self.instance = instance
            try evaluate(instance)
            try instance.run(moduleName: moduleName, in: bounds, scale: surfaceScale)
            if banner.superview != nil {
                addSubview(banner)
            }
        } catch {
            instance?.shutDown()
            instance = nil
            showLoadError(error)
        }
    }

    fileprivate func handle(_ request: ReactDevelopmentRequest) {
        uiContext.construct { handleInContext(request) }
    }

    private func handleInContext(_ request: ReactDevelopmentRequest) {
        switch request {
        case .reload:
            reload()
        case .showLogBox:
            instance?.showLogBox(in: bounds, scale: surfaceScale)
            if banner.superview != nil {
                addSubview(banner)
            }
        case .hideLogBox:
            instance?.hideLogBox()
        case .showLoadingMessage(let message, let textColor, let backgroundColor):
            showBanner(message, textColor: textColor, backgroundColor: backgroundColor)
        case .hideLoadingMessage:
            hideBanner()
        }
    }

    fileprivate func showBanner(
        _ message: String,
        textColor: Color? = nil,
        backgroundColor: Color? = nil
    ) {
        banner.show(message, textColor: textColor, backgroundColor: backgroundColor)
        banner.frame = Rect(x: 0, y: 0, width: bounds.size.width, height: 28)
        addSubview(banner)
    }

    private func hideBanner() {
        banner.removeFromSuperview()
    }

    private func showLoadError(_ error: any Error) {
        NucleusLogger(subsystem: "react-runtime").error("\(moduleName) failed to load: \(error)")
        let view = uiContext.construct { ReactLoadErrorView(error: error) }
        view.frame = bounds
        loadError?.removeFromSuperview()
        loadError = view
        addSubview(view)
    }
}

/// A weak reference to a `ReactView` that closures crossing threads can
/// hold: the view itself is not `Sendable`.
@MainActor
final class ReactViewHandle {
    weak var view: ReactView?

    init(_ view: ReactView) {
        self.view = view
    }
}

/// One load of a `ReactView`'s application: its runtime, its surface, and
/// LogBox's surface above it. A reload replaces the whole instance.
@MainActor
final class ReactApplicationInstance {
    private static let applicationSurfaceID = 1
    private static let logBoxSurfaceID = 11

    let runtime: RuntimeHost
    private weak var owner: View?
    private let frameSource: ViewPresentationFrameSource
    private var application: MountSurfaceContext?
    private var logBox: MountSurfaceContext?
    private var size = Size(width: 0, height: 0)

    init(
        owner: View,
        development: Bool,
        log: ReactJavaScriptLogger,
        developmentHandler: @escaping @MainActor @Sendable (ReactDevelopmentRequest) -> Void
    ) throws {
        self.owner = owner
        runtime = try RuntimeHost()
        try runtime.setJavaScriptLogHandler { entry in log.log(entry) }
        frameSource = ViewPresentationFrameSource(view: owner)
        try runtime.setJSWorkWakeHandler { [weak self] in
            Task { @MainActor in self?.drainPendingWork() }
        }
        try runtime.setPresentationFrameSource(frameSource)
        try runtime.setAppState("active")
        try runtime.installFabric()
        if development {
            try runtime.enableDevelopment(developmentHandler)
        }
    }

    /// Starts the application's surface under the owner.
    func run(moduleName: String, in bounds: Rect, scale: BackingScaleFactor) throws {
        application = try startSurface(
            Self.applicationSurfaceID, moduleName: moduleName, in: bounds, scale: scale)
    }

    func layout(in bounds: Rect, scale: BackingScaleFactor) {
        let changed = bounds.size != size
        size = bounds.size
        for context in [application, logBox].compactMap({ $0 }) {
            context.rootView.frame = Rect(origin: .zero, size: bounds.size)
            context.updateEnvironment(ReactSurfaceEnvironment(backingScaleFactor: scale))
            if changed {
                do {
                    try configure(context.surfaceID, size: bounds.size, scale: scale)
                } catch {
                    NucleusLogger(subsystem: "react-runtime").error(
                        "surface \(context.surfaceID) relayout failed: \(error)")
                }
            }
        }
    }

    func showLogBox(in bounds: Rect, scale: BackingScaleFactor) {
        guard logBox == nil else { return }
        do {
            logBox = try startSurface(
                Self.logBoxSurfaceID, moduleName: "LogBox", in: bounds, scale: scale)
        } catch {
            NucleusLogger(subsystem: "react-runtime").error("LogBox failed to start: \(error)")
        }
    }

    func hideLogBox() {
        guard let logBox else { return }
        self.logBox = nil
        stop(logBox)
    }

    func shutDown() {
        frameSource.cancelPresentationFrame()
        for context in [logBox, application].compactMap({ $0 }) {
            stop(context)
        }
        logBox = nil
        application = nil
    }

    private func startSurface(
        _ surfaceID: Int,
        moduleName: String,
        in bounds: Rect,
        scale: BackingScaleFactor
    ) throws -> MountSurfaceContext {
        let context = MountSurfaceContext(
            surfaceID: surfaceID,
            registry: ViewComponentViewRegistry(),
            environment: ReactSurfaceEnvironment(backingScaleFactor: scale),
            inputSink: runtime)
        context.rootView.frame = Rect(origin: .zero, size: bounds.size)
        owner?.addSubview(context.rootView)
        try runtime.registerSurface(id: surfaceID)
        runtime.mountConsumer.registerContext(context)
        size = bounds.size
        try configure(surfaceID, size: bounds.size, scale: scale)
        try runtime.runApplication(surfaceID: surfaceID, appKey: moduleName)
        return context
    }

    private func configure(_ surfaceID: Int, size: Size, scale: BackingScaleFactor) throws {
        try runtime.setDisplayMetrics(
            width: size.width, height: size.height, scale: Double(scale.value), fontScale: 1)
        try runtime.configureSurface(id: surfaceID, width: size.width, height: size.height)
    }

    private func stop(_ context: MountSurfaceContext) {
        do {
            try runtime.stopSurface(id: context.surfaceID)
        } catch {
            NucleusLogger(subsystem: "react-runtime").error(
                "surface \(context.surfaceID) failed to stop: \(error)")
        }
        runtime.mountConsumer.unregisterContext(surfaceID: context.surfaceID)
        context.rootView.removeFromSuperview()
    }

    /// JavaScript work queued from other threads (timers, network callbacks)
    /// runs on the main actor, once per wake.
    private func drainPendingWork() {
        do {
            _ = try runtime.drainPendingJSCalls()
        } catch {
            NucleusLogger(subsystem: "react-runtime").error("JavaScript work failed: \(error)")
        }
    }
}

/// React Native's animation clock on the frames of the view's context: one
/// frame callback per request, as `NucleusPresentationFrameSource` grants.
@MainActor
final class ViewPresentationFrameSource: NucleusPresentationFrameSource {
    private weak var view: View?
    private var request: FrameRequest?

    init(view: View) {
        self.view = view
    }

    func requestPresentationFrame(
        _ completion: @escaping @MainActor @Sendable (UInt64) -> Void
    ) throws {
        guard let view else { return }
        request?.cancel()
        request = view.requestFrames { [weak self] time in
            self?.request?.cancel()
            self?.request = nil
            completion(time.predictedPresentationNanoseconds)
        }
    }

    func cancelPresentationFrame() {
        request?.cancel()
        request = nil
    }
}

/// The development loading banner: a message across the top of the view.
@MainActor
final class ReactDevelopmentBanner: View {
    private let label = Label()

    override init() {
        super.init()
        label.fontSize = 12
        label.numberOfLines = 1
        addSubview(label)
    }

    func show(_ message: String, textColor: Color?, backgroundColor: Color?) {
        label.text = message
        label.textColor = textColor ?? Color(1, 1, 1, 1)
        self.backgroundColor = backgroundColor ?? Color(0.2, 0.2, 0.2, 0.9)
        setNeedsLayout()
    }

    override func layout() {
        super.layout()
        label.frame = Rect(
            x: 12, y: 6, width: max(0, bounds.size.width - 24), height: bounds.size.height - 12)
    }
}

/// What a bundle that failed to load or evaluate shows: the error and, for a
/// build error, the file it is in, until the next reload.
@MainActor
final class ReactLoadErrorView: View {
    private let title = Label()
    private let file = Label()
    private let message = Label()

    init(error: any Error) {
        super.init()
        backgroundColor = Color(0.6, 0.1, 0.1, 1)
        title.text = "The application failed to load"
        title.fontSize = 18
        title.textColor = Color(1, 1, 1, 1)
        if let error = error as? ReactBundleLoadError {
            file.text = error.file ?? ""
            message.text = error.message
        } else {
            message.text = "\(error)"
        }
        for label in [file, message] {
            label.fontSize = 13
            label.textColor = Color(1, 1, 1, 1)
            label.numberOfLines = 0
        }
        addSubview(title)
        addSubview(file)
        addSubview(message)
    }

    override func layout() {
        super.layout()
        let width = max(0, bounds.size.width - 32)
        title.frame = Rect(x: 16, y: 16, width: width, height: 24)
        file.frame = Rect(x: 16, y: 48, width: width, height: file.text.isEmpty ? 0 : 20)
        let messageTop = file.text.isEmpty ? 48.0 : 76.0
        message.frame = Rect(
            x: 16, y: messageTop, width: width,
            height: max(0, bounds.size.height - messageTop - 16))
    }
}
