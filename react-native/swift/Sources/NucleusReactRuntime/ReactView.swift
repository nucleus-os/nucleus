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
/// reload. Command-D or Control-D, the server's `d` key, and `DevMenu.show()`
/// open the developer menu.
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
    /// React Native's paused overlay, while DevTools holds the runtime paused
    /// in the debugger. The runtime pauses only its JavaScript thread, so the
    /// view keeps drawing and its Resume button keeps working.
    package private(set) var pausedOverlay: ReactDebuggerPausedOverlay?
    /// Whether Fast Refresh applies saved changes; kept across reloads.
    package private(set) var fastRefreshEnabled = true
    package private(set) var isProfiling = false
    /// Whether React Native's element inspector is showing, as the view last
    /// asked the application.
    package private(set) var isElementInspectorShown = false
    /// The developer menu, while it is open.
    package private(set) var developerMenu: ReactDeveloperMenu?
    /// The view's page in React Native DevTools, which every runtime it loads
    /// attaches to: present for a bundle from a development server, in a
    /// build that carries the inspector.
    package private(set) var inspector: ReactInspector?
    /// The frames the view reports to DevTools while it records a trace.
    private var traceFrames: FrameRequest?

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
                case .devMenu:
                    self?.showDeveloperMenu()
                }
            }
            self.packager = packager
            packager.start()
            if ReactInspector.isAvailable {
                inspector = ReactInspector(
                    appIdentifier: moduleName,
                    server: server,
                    onReload: { [weak self] in self?.reload() },
                    onPausedMessage: { [weak self] message in
                        self?.showPausedMessage(message)
                    },
                    onTracing: { [weak self] tracing in self?.reportFrames(tracing) })
            }
        }
        load()
    }

    isolated deinit {
        traceFrames?.cancel()
        loadTask?.cancel()
        packager?.stop()
        instance?.shutDown()
    }

    /// Reports each frame of the view's context to DevTools while it records
    /// a trace, as React Native's hosts report their display's frames.
    private func reportFrames(_ tracing: Bool) {
        traceFrames?.cancel()
        traceFrames = nil
        guard tracing, let inspector else { return }
        var previous: UInt64?
        traceFrames = requestFrames { time in
            let presentation = time.predictedPresentationNanoseconds
            let interval = previous.map { presentation &- $0 } ?? 0
            previous = presentation
            inspector.recordFrame(presentingAt: presentation, vsyncInterval: interval)
        }
    }

    /// Shows React Native's paused overlay with DevTools' `message`, or
    /// removes it when DevTools clears the message.
    private func showPausedMessage(_ message: String?) {
        guard let message else {
            pausedOverlay?.removeFromSuperview()
            pausedOverlay = nil
            return
        }
        if let pausedOverlay {
            pausedOverlay.message = message
        } else {
            let overlay = ReactDebuggerPausedOverlay(message: message) { [weak self] in
                self?.inspector?.resume()
            }
            pausedOverlay = overlay
            addSubview(overlay)
        }
        setNeedsLayout()
    }

    /// Loads the application again in a new runtime, discarding its state.
    public func reload() {
        load()
    }

    public override func layout() {
        super.layout()
        instance?.layout(in: bounds, scale: surfaceScale)
        loadError?.frame = bounds
        developerMenu?.frame = bounds
        banner.frame = Rect(x: 0, y: 0, width: bounds.size.width, height: 28)
        if let pausedOverlay {
            let size = pausedOverlay.preferredSize
            pausedOverlay.frame = Rect(
                x: max(0, (bounds.size.width - size.width) / 2), y: 12,
                width: min(size.width, bounds.size.width), height: size.height)
        }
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
        guard bundle.isDevelopment else { return super.handleEvent(event) }
        switch Self.developmentShortcut(event) {
        case "r":
            reload()
            return .handled
        case "d":
            showDeveloperMenu()
            return .handled
        default:
            return super.handleEvent(event)
        }
    }

    /// A development view takes focus so its shortcuts reach it when no
    /// component inside it has focus.
    public override var acceptsFirstResponder: Bool { bundle.isDevelopment }

    public override var drawsFocusRing: Bool { false }

    /// The letter of a Command or Control development shortcut: `r` to
    /// reload, `d` for the developer menu. NucleusUI names no letter keys, so
    /// this reads the text the key produced, or the control character Control
    /// produces with it where the platform composes one.
    private static func developmentShortcut(_ event: Event) -> Character? {
        guard event.type == .keyDown, !event.isARepeat,
            !event.modifierFlags.intersection([.command, .control]).isEmpty,
            event.modifierFlags.intersection([.shift, .option]).isEmpty,
            let characters = event.characters
        else { return nil }
        switch characters.lowercased() {
        case "r", "\u{12}": return "r"
        case "d", "\u{04}": return "d"
        default: return nil
        }
    }

    /// Opens the developer menu over the application.
    package func showDeveloperMenu() {
        guard bundle.isDevelopment, developerMenu == nil else { return }
        var items = [
            ReactDeveloperMenuItem(title: "Reload") { [weak self] in self?.reload() },
            ReactDeveloperMenuItem(
                title: isElementInspectorShown ? "Hide Element Inspector" : "Show Element Inspector"
            ) { [weak self] in self?.toggleElementInspector() },
            ReactDeveloperMenuItem(
                title: fastRefreshEnabled ? "Disable Fast Refresh" : "Enable Fast Refresh"
            ) { [weak self] in
                guard let self else { return }
                self.setFastRefreshEnabled(!self.fastRefreshEnabled)
            },
            ReactDeveloperMenuItem(
                title: isProfiling ? "Stop Profiling" : "Start Profiling"
            ) { [weak self] in
                guard let self else { return }
                self.setProfilingEnabled(!self.isProfiling)
            },
        ]
        if inspector != nil {
            items.append(
                ReactDeveloperMenuItem(title: "Open DevTools") { [weak self] in
                    self?.openDebugger()
                })
        }
        for title in instance?.menuItems ?? [] {
            items.append(
                ReactDeveloperMenuItem(title: title) { [weak self] in
                    self?.instance?.emitDeviceEvent(
                        "didPressMenuItem", payloadJSON: Self.titlePayload(title))
                })
        }
        // Closing the menu returns focus to what had it.
        weak let previous = window?.firstResponder
        let menu = uiContext.construct {
            ReactDeveloperMenu(items: items) { [weak self] in
                guard let self else { return }
                self.developerMenu = nil
                _ = self.window?.makeFirstResponder(previous)
            }
        }
        menu.frame = bounds
        developerMenu = menu
        addSubview(menu)
        _ = window?.makeFirstResponder(menu)
    }

    private static func titlePayload(_ title: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["title": title])
        return String(decoding: data, as: UTF8.self)
    }

    private func toggleElementInspector() {
        isElementInspectorShown.toggle()
        instance?.emitDeviceEvent("toggleElementInspector")
    }

    private func load() {
        developerMenu?.close()
        isElementInspectorShown = false
        loadTask?.cancel()
        loadTask = nil
        instance?.shutDown()
        instance = nil
        loadError?.removeFromSuperview()
        loadError = nil

        switch bundle.source {
        case .bytecode(let url):
            start { runtime in runtime.evaluateBytecode(at: url.path) }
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
                    let fastRefresh = self.fastRefreshEnabled
                    self.start { runtime in
                        let evaluation = runtime.evaluateJavaScriptSource(
                            source, sourceUrl: server.bundleURL.absoluteString)
                        runtime.callFunctionOnModule(
                            "HMRClient",
                            method: "setup",
                            argumentsJSON: server.hotModuleReplacementSetupArguments(
                                fastRefresh: fastRefresh))
                        return evaluation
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

    /// Creates the runtime and queues the bundle's evaluation with
    /// `evaluate`, which returns the evaluation's call. Once the JavaScript
    /// thread has evaluated the bundle, the application's surface runs; a
    /// bundle that fails to evaluate shows its error instead.
    private func start(_ evaluate: (RuntimeHost) -> RuntimeCall) {
        // Loads finish on later main-actor turns, outside the scope the view
        // was constructed in; what they create belongs to the view's context.
        uiContext.construct { startInContext(evaluate) }
    }

    private func startInContext(_ evaluate: (RuntimeHost) -> RuntimeCall) {
        let instance: ReactApplicationInstance
        do {
            let handle = handle
            let server: ReactDevelopmentServer? =
                if case .developmentServer(let server) = bundle.source { server } else { nil }
            instance = try ReactApplicationInstance(
                owner: self,
                developmentStorage: bundle.isDevelopment ? developmentStorage : nil,
                inspector: inspector,
                log: ReactJavaScriptLogger(moduleName: moduleName, server: server)
            ) { request in
                handle.view?.handle(request)
            }
        } catch {
            showLoadError(error)
            return
        }
        self.instance = instance
        let evaluation = evaluate(instance.runtime)
        loadTask = Task { [weak self] in
            do {
                _ = try await evaluation.value
                guard let self, self.instance === instance else { return }
                self.uiContext.construct {
                    instance.run(
                        moduleName: self.moduleName, in: self.bounds, scale: self.surfaceScale)
                }
                if self.banner.superview != nil {
                    self.addSubview(self.banner)
                }
            } catch {
                guard let self, self.instance === instance else { return }
                instance.shutDown()
                self.instance = nil
                self.showLoadError(error)
            }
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
        case .setHotLoadingEnabled(let enabled):
            setFastRefreshEnabled(enabled)
        case .fastRefreshApplied:
            // The host log is where a headless session sees an edit apply.
            NucleusLogger(subsystem: "react-runtime").info("\(moduleName): Fast Refresh applied")
        case .toggleElementInspector:
            toggleElementInspector()
        case .addMenuItem(let title):
            instance?.addMenuItem(title)
        case .setProfilingEnabled(let enabled):
            setProfilingEnabled(enabled)
        case .showDevMenu:
            showDeveloperMenu()
        case .openDebugger:
            openDebugger()
        }
    }

    /// Asks the development server to open React Native DevTools on the
    /// view's page, logging why when it cannot.
    private func openDebugger() {
        let log = NucleusLogger(subsystem: "react-runtime")
        guard let inspector else {
            log.error(
                "\(moduleName): React Native DevTools needs a development server bundle"
                    + " and a build with the inspector")
            return
        }
        let moduleName = moduleName
        Task {
            do {
                try await inspector.openDebugger()
            } catch {
                log.error("\(moduleName): \(error)")
            }
        }
    }

    private func setFastRefreshEnabled(_ enabled: Bool) {
        fastRefreshEnabled = enabled
        instance?.callFunction("HMRClient", method: enabled ? "enable" : "disable")
    }

    /// Starts the sampling profiler, or stops it and writes its profile into
    /// the view's development storage, logging where.
    private func setProfilingEnabled(_ enabled: Bool) {
        guard enabled != isProfiling, let runtime = instance?.runtime else { return }
        let log = NucleusLogger(subsystem: "react-runtime")
        isProfiling = enabled
        if enabled {
            runtime.startSamplingProfiler()
            return
        }
        let moduleName = moduleName
        do {
            let directory = developmentStorage.appendingPathComponent("profiles")
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: Date())
                .replacingOccurrences(of: ":", with: "-")
            let profile = directory.appendingPathComponent("\(stamp).cpuprofile")
            let written = runtime.stopSamplingProfiler(writingTo: profile.path)
            Task {
                do {
                    _ = try await written.value
                    log.info("\(moduleName) profile written to \(profile.path)")
                } catch {
                    log.error("\(moduleName) profiling failed: \(error)")
                }
            }
        } catch {
            log.error("\(moduleName) profiling failed: \(error)")
        }
    }

    /// Where the view keeps what development produces and remembers, such as
    /// profiles and React DevTools' settings: a directory per application in
    /// the user's caches.
    package var developmentStorage: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nucleus/React/\(moduleName)", isDirectory: true)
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
    private weak var inspector: ReactInspector?
    private let frameSource: ViewPresentationFrameSource
    private var application: MountSurfaceContext?
    private var logBox: MountSurfaceContext?
    private var size = Size(width: 0, height: 0)

    init(
        owner: View,
        developmentStorage: URL?,
        inspector: ReactInspector?,
        log: ReactJavaScriptLogger,
        developmentHandler: @escaping @MainActor @Sendable (ReactDevelopmentRequest) -> Void
    ) throws {
        self.owner = owner
        self.inspector = inspector
        runtime = try RuntimeHost(textSystem: owner.uiContext.services.textSystem)
        runtime.installImagePipeline(owner.uiContext.imageRequests)
        runtime.setJavaScriptLogHandler { entry in log.log(entry) }
        frameSource = ViewPresentationFrameSource(view: owner)
        runtime.setPresentationFrameSource(frameSource)
        runtime.setAppState("active")
        runtime.installFabric()
        if let developmentStorage {
            runtime.enableDevelopment(storage: developmentStorage, developmentHandler)
        }
        if let inspector {
            runtime.attach(to: inspector)
        }
    }

    /// Starts the application's surface under the owner.
    func run(moduleName: String, in bounds: Rect, scale: BackingScaleFactor) {
        application = startSurface(
            Self.applicationSurfaceID, moduleName: moduleName, in: bounds, scale: scale)
    }

    func layout(in bounds: Rect, scale: BackingScaleFactor) {
        let changed = bounds.size != size
        size = bounds.size
        for context in [application, logBox].compactMap({ $0 }) {
            context.rootView.frame = Rect(origin: .zero, size: bounds.size)
            context.updateEnvironment(ReactSurfaceEnvironment(backingScaleFactor: scale))
            if changed {
                configure(context.surfaceID, size: bounds.size, scale: scale)
            }
        }
    }

    func showLogBox(in bounds: Rect, scale: BackingScaleFactor) {
        guard logBox == nil else { return }
        logBox = startSurface(Self.logBoxSurfaceID, moduleName: "LogBox", in: bounds, scale: scale)
    }

    func hideLogBox() {
        guard let logBox else { return }
        self.logBox = nil
        stop(logBox)
    }

    /// The developer menu's items JavaScript added, in the order it added
    /// them; a reload starts over, as the application adds them again.
    private(set) var menuItems: [String] = []

    func addMenuItem(_ title: String) {
        if !menuItems.contains(title) { menuItems.append(title) }
    }

    /// Emits `name` through React Native's device event emitter.
    func emitDeviceEvent(_ name: String, payloadJSON: String = "") {
        runtime.emitDeviceEvent(name: name, payloadJson: payloadJSON)
    }

    /// Calls `method` on the callable JavaScript module `module`.
    func callFunction(_ module: String, method: String, argumentsJSON: String = "[]") {
        runtime.callFunctionOnModule(module, method: method, argumentsJSON: argumentsJSON)
    }

    /// Stops the surfaces. A runtime paused in the debugger is resumed, so its
    /// JavaScript thread can finish and the runtime can be destroyed.
    func shutDown() {
        inspector?.resume()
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
    ) -> MountSurfaceContext {
        let context = MountSurfaceContext(
            surfaceID: surfaceID,
            registry: ViewComponentViewRegistry(),
            environment: ReactSurfaceEnvironment(backingScaleFactor: scale),
            inputSink: runtime)
        context.rootView.frame = Rect(origin: .zero, size: bounds.size)
        owner?.addSubview(context.rootView)
        runtime.registerSurface(id: surfaceID)
        runtime.mountConsumer.registerContext(context)
        size = bounds.size
        configure(surfaceID, size: bounds.size, scale: scale)
        runtime.runApplication(surfaceID: surfaceID, appKey: moduleName)
        return context
    }

    private func configure(_ surfaceID: Int, size: Size, scale: BackingScaleFactor) {
        runtime.setDisplayMetrics(
            width: size.width, height: size.height, scale: Double(scale.value), fontScale: 1)
        runtime.configureSurface(id: surfaceID, width: size.width, height: size.height)
    }

    private func stop(_ context: MountSurfaceContext) {
        runtime.stopSurface(id: context.surfaceID)
        runtime.mountConsumer.unregisterContext(surfaceID: context.surfaceID)
        context.rootView.removeFromSuperview()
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

/// React Native's paused overlay: DevTools' paused message and a Resume
/// button, at the top of a view whose runtime is paused in the debugger.
@MainActor
package final class ReactDebuggerPausedOverlay: View {
    private let label = Label()
    /// The button that resumes the runtime.
    package let resumeButton = Button(title: "Resume")

    init(message: String, onResume: @escaping @MainActor () -> Void) {
        super.init()
        backgroundColor = Color(1, 1, 0.75, 1)
        cornerRadius = 6
        label.text = message
        label.fontSize = 13
        label.numberOfLines = 1
        label.textColor = Color(0.1, 0.1, 0.1, 1)
        resumeButton.foregroundColor = Color(0.1, 0.1, 0.1, 1)
        resumeButton.onPress { _ in onResume() }
        addSubview(label)
        addSubview(resumeButton)
    }

    /// DevTools' paused message.
    package var message: String {
        get { label.text }
        set {
            label.text = newValue
            setNeedsLayout()
        }
    }

    /// The overlay's size: its message on one line beside the button.
    var preferredSize: Size {
        Size(width: label.intrinsicContentSize.width + 120, height: 32)
    }

    package override func layout() {
        super.layout()
        resumeButton.frame = Rect(
            x: max(0, bounds.size.width - 88), y: 2, width: 84, height: bounds.size.height - 4)
        label.frame = Rect(
            x: 12, y: 6, width: max(0, bounds.size.width - 112),
            height: bounds.size.height - 12)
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
