import Foundation
import NucleusDiagnostics
import NucleusReactRuntime
import NucleusReactRuntimeCxx
internal import NucleusUI
import Synchronization
import Testing

struct ReactTestFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// What the tests bundle and serve applications with: Node, the Hermes
/// compiler the runtime ships, and the JavaScript test tree Collider
/// assembles from the workspace and its test applications.
@MainActor
struct ReactTestToolchain {
    let tree: URL
    let node: String
    let hermesc: String

    static func current() throws -> ReactTestToolchain {
        let environment = ProcessInfo.processInfo.environment
        func required(_ name: String) throws -> String {
            guard let value = environment[name], !value.isEmpty else {
                throw ReactTestFailure("\(name) is required to run React Native applications")
            }
            return value
        }
        return try ReactTestToolchain(
            tree: URL(fileURLWithPath: required("NUCLEUS_REACT_TEST_TREE")),
            node: required("NUCLEUS_NODE"),
            hermesc: required("NUCLEUS_NATIVE_SDK_ROOT") + "/rn/lib/rn/hermes/bin/hermesc")
    }

    private var nucleusReact: String {
        tree.appendingPathComponent("packages/app/tools/nucleus-react.js").path
    }

    /// A writable copy of the test application `name`: its own files, and a
    /// `node_modules` laid out as Bun's isolated install lays out an
    /// application's, a directory of links to where each dependency really
    /// lives. Metro serves only files under the project root or a watch
    /// folder, so the copy cannot link the tree's `node_modules` directory
    /// itself: the links inside it would sit outside every watch folder.
    func copyApplication(_ name: String) throws -> URL {
        let files = FileManager.default
        let source = tree.appendingPathComponent("test-apps/\(name)")
        let copy = files.temporaryDirectory.appendingPathComponent(
            "nucleus-react-\(name)-\(UUID().uuidString)")
        try files.createDirectory(at: copy, withIntermediateDirectories: true)
        for entry in try files.contentsOfDirectory(atPath: source.path) {
            let from = source.appendingPathComponent(entry)
            let to = copy.appendingPathComponent(entry)
            if entry == "node_modules" {
                try linkDependencies(from: from, to: to)
            } else {
                try files.copyItem(at: from, to: to)
            }
        }
        return copy
    }

    /// Links each package in `source`, a `node_modules` directory, from
    /// `destination` to the package's real directory. A scope directory is
    /// recreated and its packages linked one by one.
    private func linkDependencies(from source: URL, to destination: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        for entry in try files.contentsOfDirectory(atPath: source.path) {
            let from = source.appendingPathComponent(entry)
            let to = destination.appendingPathComponent(entry)
            if entry.hasPrefix("@") {
                try linkDependencies(from: from, to: to)
            } else {
                try files.createSymbolicLink(
                    at: to, withDestinationURL: from.resolvingSymlinksInPath())
            }
        }
    }

    /// Bundles `application` to Hermes bytecode with `nucleus-react bundle`.
    func bundle(_ application: URL) throws -> URL {
        let output = application.appendingPathComponent("main.hbc")
        let result = try run([
            nucleusReact, "bundle",
            "--project-root", application.path,
            "--entry", "index.tsx",
            "--hermesc", hermesc,
            "--out", output.path,
        ])
        guard result.status == 0 else {
            throw ReactTestFailure("nucleus-react bundle failed:\n\(result.output)")
        }
        return output
    }

    /// Serves `application` with `nucleus-react start` on a free port.
    func serve(_ application: URL) async throws -> ReactTestServer {
        let probe = try run([
            "-e",
            "const s=require('net').createServer().listen(0,'127.0.0.1',"
                + "()=>{console.log(s.address().port);s.close()})",
        ])
        guard probe.status == 0,
            let port = Int(probe.output.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            throw ReactTestFailure("could not find a free port: \(probe.output)")
        }
        let server = try ReactTestServer(
            node: node,
            arguments: [
                nucleusReact, "start",
                "--project-root", application.path,
                "--host", "127.0.0.1",
                "--port", String(port),
            ],
            port: port)
        try await server.waitUntilServing()
        return server
    }

    private func run(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Output a child process writes, collected as it arrives.
private final class ProcessOutput: Sendable {
    private let text = Mutex("")

    func append(_ data: Data) {
        let chunk = String(decoding: data, as: UTF8.self)
        text.withLock { $0 += chunk }
    }

    var value: String { text.withLock { $0 } }
}

/// A running `nucleus-react start`, stopped when the test releases it.
@MainActor
final class ReactTestServer {
    let origin: URL
    private let process: Process
    private let output = ProcessOutput()

    init(node: String, arguments: [String], port: Int) throws {
        origin = URL(string: "http://127.0.0.1:\(port)")!
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["CI": "1"]) {
            $1
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        self.process = process
        pipe.fileHandleForReading.readabilityHandler = { [output] handle in
            output.append(handle.availableData)
        }
        try process.run()
    }

    isolated deinit {
        process.terminate()
        process.waitUntilExit()
    }

    var log: String { output.value }

    func waitUntilServing() async throws {
        let deadline = ContinuousClock.now + .seconds(120)
        while !log.contains("nucleus-react: serving") {
            guard process.isRunning else {
                throw ReactTestFailure("nucleus-react start exited:\n\(log)")
            }
            guard ContinuousClock.now < deadline else {
                throw ReactTestFailure("nucleus-react start did not begin serving:\n\(log)")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Broadcasts `reload` on the server's `/message` socket, as its `r` key
    /// does.
    func broadcastReload() async throws {
        let (events, continuation) = AsyncStream<Bool>.makeStream()
        let socket = ReactWebSocket(
            events: ReactWebSocketEvents(
                didConnect: { connected, _ in continuation.yield(connected) },
                didReceiveText: { _ in },
                didClose: { _ in continuation.finish() }))
        socket.connect(url: "ws://127.0.0.1:\(origin.port!)/message")
        var iterator = events.makeAsyncIterator()
        guard await iterator.next() == true else {
            throw ReactTestFailure("could not connect to /message")
        }
        socket.send(text: #"{"version":2,"method":"reload"}"#)
        // The server relays the broadcast before it handles the close.
        try await Task.sleep(for: .milliseconds(200))
        socket.close(reason: "done")
    }
}

/// A `ReactView` in a window of an in-memory scene, as an application places
/// it.
@MainActor
struct ReactTestHost {
    let uiContext = UIContext(services: .inMemory(), runtimeHost: .inMemory())
    let view: ReactView
    let window: Window
    let scene: WindowScene
    /// The host log while the view runs.
    let log: ReactTestLog
    /// The development server the view loads from, if any.
    let server: ReactTestServer?

    /// A view loading `bundle`, or the development bundle `server` serves.
    init(
        bundle: ReactBundle? = nil, server: ReactTestServer? = nil, moduleName: String,
        size: Size = Size(width: 320, height: 240)
    ) throws {
        guard let bundle = bundle ?? server.map({ .developmentServer($0.origin) }) else {
            throw ReactTestFailure("a test host needs a bundle or a development server")
        }
        log = try ReactTestLog()
        self.server = server
        let frame = Rect(origin: .zero, size: size)
        let (view, window) = uiContext.construct {
            let view = ReactView(bundle: bundle, moduleName: moduleName)
            let window = Window(title: moduleName, frame: frame)
            window.setContentView(view)
            window.orderFront()
            return (view, window)
        }
        view.frame = frame
        self.view = view
        self.window = window
        scene = WindowScene(inMemoryWindows: [window])
        scene.displayBounds = frame
        view.layoutIfNeeded()
    }

    func resize(to size: Size) {
        view.frame = Rect(origin: .zero, size: size)
        view.layoutIfNeeded()
    }

    /// The surface roots in the view: the application's, then LogBox's
    /// while it shows.
    var surfaces: [ReactRootView] {
        view.subviews.compactMap { $0 as? ReactRootView }
    }

    func hostView(_ nativeID: String) -> ReactHostView? {
        func search(_ view: View) -> ReactHostView? {
            if let host = view as? ReactHostView, host.nativeID == nativeID { return host }
            for child in view.subviews {
                if let found = search(child) { return found }
            }
            return nil
        }
        return surfaces.first.flatMap(search)
    }

    func text(_ nativeID: String) -> String? {
        (hostView(nativeID) as? ReactParagraphView)?.text
    }

    /// Every paragraph's text under `root`.
    func texts(in root: View) -> [String] {
        var texts: [String] = []
        func collect(_ view: View) {
            if let paragraph = view as? ReactParagraphView { texts.append(paragraph.text) }
            view.subviews.forEach(collect)
        }
        collect(root)
        return texts
    }

    /// A press and release of the primary button over the view `nativeID`
    /// names, delivered to the scene.
    func press(_ nativeID: String) throws {
        guard let target = hostView(nativeID) else {
            throw ReactTestFailure("no view has nativeID \(nativeID)")
        }
        let bounds = target.bounds
        let center = target.convert(
            Point(x: bounds.size.width / 2, y: bounds.size.height / 2), to: view)
        _ = scene.dispatchEvent(
            Event(
                type: .pointerDown, location: center, button: .left, activeButtons: [.left],
                pointerTool: .mouse, clickCount: 1))
        _ = scene.dispatchEvent(
            Event(
                type: .pointerUp, location: center, button: .left, pointerTool: .mouse,
                clickCount: 1))
    }

    /// The scroll view of the `ScrollView` (or list) `nativeID` names.
    func scrollView(_ nativeID: String) -> ReactScrollView? {
        hostView(nativeID)?.subviews.lazy.compactMap { $0 as? ReactScrollView }.first
    }

    /// A drag of the primary button from the center of the view `nativeID`
    /// names, in ten steps a second apart: slow enough that it comes to rest
    /// where it is released.
    func drag(_ nativeID: String, by delta: Point) throws {
        guard let target = hostView(nativeID) else {
            throw ReactTestFailure("no view has nativeID \(nativeID)")
        }
        let bounds = target.bounds
        let start = target.convert(
            Point(x: bounds.size.width / 2, y: bounds.size.height / 2), to: view)
        func at(_ step: Int) -> Point {
            Point(
                x: start.x + delta.x * Double(step) / 10, y: start.y + delta.y * Double(step) / 10)
        }
        _ = scene.dispatchEvent(
            Event(
                type: .pointerDown, location: start, button: .left, activeButtons: [.left],
                pointerTool: .mouse, clickCount: 1))
        for step in 1...10 {
            _ = scene.dispatchEvent(
                Event(
                    type: .pointerDragged, location: at(step),
                    timestampNanoseconds: UInt64(step) * 1_000_000_000, button: .left,
                    activeButtons: [.left], pointerTool: .mouse))
        }
        _ = scene.dispatchEvent(
            Event(
                type: .pointerUp, location: at(10), timestampNanoseconds: 11_000_000_000,
                button: .left, pointerTool: .mouse, clickCount: 1))
    }

    /// Lets the runtime's main-actor work run for `duration`.
    func run(for duration: Duration) async throws {
        let deadline = ContinuousClock.now + duration
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            view.layoutIfNeeded()
        }
    }

    /// The ends of the host log and the server's output, for a failure.
    var diagnostics: String {
        func tail(_ text: String) -> String {
            String(
                text.split(separator: "\n", omittingEmptySubsequences: false).suffix(40)
                    .joined(separator: "\n"))
        }
        var report = "host log:\n\(tail(log.contents))"
        if let server { report += "\nserver output:\n\(tail(server.log))" }
        return report
    }

    /// Lets the runtime's main-actor work run until `condition` holds.
    func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(60),
        _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw ReactTestFailure(
                    "timed out waiting until \(description); the view shows "
                        + "\(surfaces.map { texts(in: $0) })\n" + diagnostics)
            }
            try await Task.sleep(for: .milliseconds(20))
            view.layoutIfNeeded()
        }
    }
}

/// The host log, written to a file while a test runs.
final class ReactTestLog {
    let url: URL
    private let handle: FileHandle

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "nucleus-react-log-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw ReactTestFailure("could not create \(url.path)")
        }
        handle = try FileHandle(forWritingTo: url)
        NucleusLogging.redirect(toFileDescriptor: handle.fileDescriptor)
    }

    var contents: String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    deinit {
        NucleusLogging.resetToStandardError()
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }
}

@MainActor
@Suite(.serialized) struct ReactApplicationTests {
    @Test func aBundledApplicationRunsLaysOutAndAnswersAPress() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try toolchain.copyApplication("counter")
        let host = try ReactTestHost(
            bundle: .bytecode(at: try toolchain.bundle(application)), moduleName: "Counter")

        try await host.waitUntil("the counter renders") {
            host.text("greeting") == "Hello" && host.text("count") == "count: 0"
        }
        // Yoga laid the button out from its style, inside the root's padding.
        let button = try #require(host.hostView("increment"))
        #expect(button.frame.size == Size(width: 120, height: 40))
        #expect(button.convert(Point(x: 0, y: 0), to: host.view).x == 16)

        try host.press("increment")
        try await host.waitUntil("the press reaches JavaScript") {
            host.text("count") == "count: 1"
        }

        host.resize(to: Size(width: 480, height: 360))
        try await host.waitUntil("the surface lays out to the new size") {
            host.surfaces.first?.frame.size == Size(width: 480, height: 360)
        }
        #expect(host.text("count") == "count: 1")
    }

    /// A FlatList of a thousand rows scrolls by wheel and by drag, renders the
    /// rows scrolling brings into view, and moves on `scrollToIndex`; a drag
    /// that begins on a pressable row scrolls without pressing it.
    @Test func aFlatListScrollsRendersTheRowsItReachesAndJumpsToAnIndex() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try toolchain.copyApplication("list")
        let host = try ReactTestHost(
            bundle: .bytecode(at: try toolchain.bundle(application)), moduleName: "List")

        try await host.waitUntil("the list renders") {
            host.hostView("row-0") != nil && host.text("pressed") == "pressed: none"
        }
        let scroll = try #require(host.scrollView("list"))
        let listHost = try #require(host.hostView("list"))
        let geometry =
            "list frame \(listHost.frame), scroll frame \(scroll.frame), "
            + "content \(scroll.contentSize), offset \(scroll.contentOffset), "
            + "maximum \(scroll.maximumOffset)"
        #expect(
            host.hostView("row-600") == nil, "the list renders a window of its rows: \(geometry)")
        #expect(scroll.contentSize.height == 40_000)

        // The wheel: forty steps of 250 points reach row 250.
        let over = scroll.convert(Point(x: 100, y: 100), to: host.view)
        for _ in 0..<40 {
            _ = host.scene.dispatchEvent(
                Event(
                    type: .scrollWheel, location: over, scrollDeltaY: 250, scrollSource: .finger,
                    scrollPhase: .changed))
        }
        _ = host.scene.dispatchEvent(
            Event(type: .scrollWheel, location: over, scrollSource: .finger, scrollPhase: .ended))
        #expect(
            scroll.contentOffset.y == 10_000,
            "\(scroll.contentOffset), \(scroll.frame), max \(scroll.maximumOffset)")
        try await host.waitUntil("scrolling renders the rows it reaches") {
            host.hostView("row-252") != nil
        }

        // A drag that begins on a row scrolls the list and presses nothing.
        try host.drag("row-252", by: Point(x: 0, y: -100))
        #expect(scroll.contentOffset.y == 10_100)
        try await host.run(for: .milliseconds(500))
        #expect(host.text("pressed") == "pressed: none")

        // A press that doesn't travel still presses the row it lands on.
        try host.press("row-255")
        try await host.waitUntil("the row's press reaches JavaScript") {
            host.text("pressed") == "pressed: 255"
        }

        try host.press("jump")
        try await host.waitUntil("scrollToIndex moves the list and renders the row") {
            scroll.contentOffset.y == 36_000 && host.hostView("row-900") != nil
        }
    }

    @Test func aServedApplicationRefreshesInPlaceShowsBuildErrorsAndReloads() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try toolchain.copyApplication("counter")
        let server = try await toolchain.serve(application)
        let host = try ReactTestHost(server: server, moduleName: "Counter")

        try await host.waitUntil("the served counter renders", timeout: .seconds(300)) {
            host.text("count") == "count: 0"
        }
        try host.press("increment")
        try await host.waitUntil("the press reaches JavaScript") {
            host.text("count") == "count: 1"
        }

        // Fast Refresh: the edited component updates and the counter keeps
        // its state.
        let greeting = application.appendingPathComponent("Greeting.tsx")
        let original = try String(contentsOf: greeting, encoding: .utf8)
        try original.replacingOccurrences(of: ">Hello<", with: ">Hello again<")
            .write(to: greeting, atomically: true, encoding: .utf8)
        try await host.waitUntil("Fast Refresh applies the edit", timeout: .seconds(120)) {
            host.text("greeting") == "Hello again"
        }
        #expect(host.text("count") == "count: 1")

        // A build error shows LogBox over the application until the file
        // builds again, its source section, inside a scroll view, naming the
        // file.
        try "export function Greeting( {\n".write(to: greeting, atomically: true, encoding: .utf8)
        try await host.waitUntil("LogBox shows the build error", timeout: .seconds(120)) {
            guard host.surfaces.count == 2 else { return false }
            let texts = host.texts(in: host.surfaces[1])
            return texts.contains("Syntax Error")
                && texts.contains { $0.contains("Unexpected token") }
                && texts.contains { $0.contains("Greeting.tsx") }
        }
        try original.write(to: greeting, atomically: true, encoding: .utf8)
        try await host.waitUntil("LogBox hides once the file builds", timeout: .seconds(120)) {
            host.surfaces.count == 1 && host.text("greeting") == "Hello"
        }
        #expect(host.text("count") == "count: 1")

        // The server's reload loads the application again, from its start.
        try await server.broadcastReload()
        try await host.waitUntil("the reload remounts the application", timeout: .seconds(120)) {
            host.text("count") == "count: 0"
        }
    }

    @Test func aServedApplicationLogsConsoleOutputAndSymbolicatedExceptions() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try toolchain.copyApplication("counter")
        try """
        export function Thrower(): never {
          console.warn('Thrower renders');
          throw new Error('Thrower failed');
        }

        """.write(
            to: application.appendingPathComponent("Thrower.tsx"), atomically: true,
            encoding: .utf8)
        let index = application.appendingPathComponent("index.tsx")
        try (try String(contentsOf: index, encoding: .utf8))
            .replacingOccurrences(
                of: "import { Greeting } from './Greeting';",
                with: "import { Greeting } from './Greeting';\nimport { Thrower } from './Thrower';"
            )
            .replacingOccurrences(
                of: "      <Greeting />",
                with: "      <Greeting />\n      {count > 0 ? <Thrower /> : null}"
            )
            .write(to: index, atomically: true, encoding: .utf8)
        let server = try await toolchain.serve(application)
        let host = try ReactTestHost(server: server, moduleName: "Counter")

        try await host.waitUntil("the served counter renders", timeout: .seconds(300)) {
            host.text("count") == "count: 0"
        }
        try host.press("increment")
        // The exception's stack names the application's source, not the
        // bundle: the development server symbolicated it.
        // React's own console report of the error carries the component
        // stack, whose frames name the bundle; the exception's symbolicated
        // stack is the one that names the source file.
        try await host.waitUntil("the symbolicated exception is logged", timeout: .seconds(60)) {
            host.log.contents.split(separator: "\n").contains {
                $0.contains("at Thrower (") && $0.contains("Thrower.tsx:3:")
            }
        }
        let lines = host.log.contents.split(separator: "\n")
        #expect(lines.contains { $0.contains("[warning][react-native] Counter: Thrower renders") })
        #expect(
            lines.contains {
                $0.contains("[error][react-native] Counter: ") && $0.contains("Thrower failed")
            })
    }

    @Test func aServerThatCannotBuildTheBundleShowsItsError() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try toolchain.copyApplication("counter")
        // A side-effect import: an import whose bindings go unused is removed by
        // the TypeScript transform before Metro resolves it.
        try "import './Missing';\n".write(
            to: application.appendingPathComponent("index.tsx"), atomically: true,
            encoding: .utf8)
        let server = try await toolchain.serve(application)
        let host = try ReactTestHost(server: server, moduleName: "Counter")

        try await host.waitUntil("the load error shows", timeout: .seconds(300)) {
            host.view.subviews.contains { view in
                host.texts(in: view).isEmpty
                    && view.subviews.contains { ($0 as? Label)?.text.contains("Missing") == true }
            }
        }
        #expect(host.surfaces.isEmpty)
    }
}
