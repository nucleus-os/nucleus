import Foundation
import NucleusDiagnostics
import NucleusReactRuntime
import NucleusReactRuntimeCxx
import NucleusTextBackend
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

    /// Serves `application` with `nucleus-react start` on a free port, with
    /// `environment` added to the server's.
    func serve(
        _ application: URL, environment: [String: String] = [:]
    ) async throws -> ReactTestServer {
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
            environment: environment,
            port: port)
        try await server.waitUntilServing()
        return server
    }

    /// The debugger socket of the page Metro lists for the device
    /// `deviceID`, once the device has registered it.
    @MainActor
    func inspectorTarget(
        of server: ReactTestServer, deviceID: String, timeout: Duration = .seconds(60)
    ) async throws -> String {
        let deadline = ContinuousClock.now + timeout
        while true {
            let listing = try run([
                "-e",
                "fetch(process.argv[1]).then((r) => r.text()).then(console.log)",
                server.origin.appendingPathComponent("json/list").absoluteString,
            ])
            if listing.status == 0,
                let targets = try? JSONSerialization.jsonObject(with: Data(listing.output.utf8))
                    as? [[String: Any]],
                let target = targets.first(where: {
                    ($0["reactNative"] as? [String: Any])?["logicalDeviceId"] as? String
                        == deviceID
                }),
                let url = target["webSocketDebuggerUrl"] as? String
            {
                return url
            }
            guard ContinuousClock.now < deadline else {
                throw ReactTestFailure(
                    "Metro lists no page for device \(deviceID): \(listing.output)\n"
                        + "server output:\n\(server.log)")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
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

    init(node: String, arguments: [String], environment: [String: String], port: Int) throws {
        origin = URL(string: "http://127.0.0.1:\(port)")!
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment
            .merging(environment) { $1 }
            .merging(["CI": "1"]) { $1 }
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

    /// Broadcasts `method` on the server's `/message` socket, as its `r` key
    /// does for `reload` and its `d` key for `devMenu`.
    func broadcast(_ method: String) async throws {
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
        socket.send(text: #"{"version":2,"method":""# + method + #""}"#)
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
        // Text measures and draws through Skia, as in an application.
        SkiaTextLayoutBackend.install(in: uiContext.services.textSystem)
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

    /// A press at the center of the first paragraph under `root` whose text
    /// satisfies `matches`.
    func pressText(in root: View, where matches: (String) -> Bool) throws {
        func search(_ view: View) -> ReactParagraphView? {
            if let paragraph = view as? ReactParagraphView, matches(paragraph.text) {
                return paragraph
            }
            for child in view.subviews {
                if let found = search(child) { return found }
            }
            return nil
        }
        guard let paragraph = search(root) else {
            throw ReactTestFailure("no paragraph matches: \(texts(in: root))")
        }
        let bounds = paragraph.bounds
        press(at: Point(x: bounds.size.width / 2, y: bounds.size.height / 2), in: paragraph)
    }

    /// A press and release of the primary button at `location`, in the
    /// coordinates of `target`, delivered to the scene.
    func press(at location: Point, in target: View) {
        let point = target.convert(location, to: view)
        _ = scene.dispatchEvent(
            Event(
                type: .pointerDown, location: point, button: .left, activeButtons: [.left],
                pointerTool: .mouse, clickCount: 1))
        _ = scene.dispatchEvent(
            Event(
                type: .pointerUp, location: point, button: .left, pointerTool: .mouse,
                clickCount: 1))
    }

    /// A drag of the primary button between two points of `target`.
    func drag(from start: Point, to end: Point, in target: View) {
        let from = target.convert(start, to: view)
        let to = target.convert(end, to: view)
        _ = scene.dispatchEvent(
            Event(
                type: .pointerDown, location: from, button: .left, activeButtons: [.left],
                pointerTool: .mouse, clickCount: 1))
        _ = scene.dispatchEvent(
            Event(
                type: .pointerDragged, location: to, button: .left, activeButtons: [.left],
                pointerTool: .mouse))
        _ = scene.dispatchEvent(
            Event(type: .pointerUp, location: to, button: .left, pointerTool: .mouse))
    }

    /// A key press with `modifiers`, delivered to the scene.
    func key(_ characters: String, modifiers: EventModifierFlags = []) {
        _ = scene.dispatchEvent(
            Event(type: .keyDown, modifierFlags: modifiers, characters: characters))
    }

    /// The single-line editor of the `TextInput` `nativeID` names.
    func textField(_ nativeID: String) -> TextField? {
        hostView(nativeID)?.subviews.lazy.compactMap { $0 as? TextField }.first
    }

    /// The image view showing the source of the `Image` `nativeID` names,
    /// above its default source.
    func imageView(_ nativeID: String) -> ImageView? {
        hostView(nativeID)?.subviews.last as? ImageView
    }

    /// The multiline editor of the `TextInput` `nativeID` names.
    func textView(_ nativeID: String) -> TextView? {
        hostView(nativeID)?.subviews.lazy.compactMap { $0 as? TextView }.first
    }

    /// The return key, delivered to the scene.
    func returnKey() {
        _ = scene.dispatchEvent(Event(type: .keyDown, keyCode: .return, characters: "\r"))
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

    /// JavaScript runs on the runtime's own thread: while a press handler
    /// runs for a second, the main actor keeps turning and laying the view
    /// out, and the press still applies.
    @Test func aLongPressHandlerLeavesTheMainActorFree() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try toolchain.copyApplication("counter")
        try """
        import { useState } from 'react';
        import { AppRegistry, Pressable, Text, View } from 'react-native';

        function Blocking() {
          const [count, setCount] = useState(0);
          return (
            <View style={{ flex: 1, padding: 16 }}>
              <Pressable
                nativeID="increment"
                style={{ width: 120, height: 40, backgroundColor: '#3478f6' }}
                onPress={() => {
                  const end = Date.now() + 1000;
                  while (Date.now() < end) {
                    // The handler holds the JavaScript thread for a second.
                  }
                  setCount((value) => value + 1);
                }}
              >
                <Text nativeID="count">{`count: ${count}`}</Text>
              </Pressable>
            </View>
          );
        }

        AppRegistry.registerComponent('Blocking', () => Blocking);

        """.write(
            to: application.appendingPathComponent("index.tsx"), atomically: true,
            encoding: .utf8)
        let host = try ReactTestHost(
            bundle: .bytecode(at: try toolchain.bundle(application)), moduleName: "Blocking")
        try await host.waitUntil("the counter renders") { host.text("count") == "count: 0" }

        try host.press("increment")
        var longestTurn = Duration.zero
        var last = ContinuousClock.now
        let end = last + .seconds(1)
        while ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
            host.view.layoutIfNeeded()
            let now = ContinuousClock.now
            longestTurn = max(longestTurn, now - last)
            last = now
        }
        #expect(longestTurn < .milliseconds(250), "the main actor stalled for \(longestTurn)")
        try await host.waitUntil("the press applies") { host.text("count") == "count: 1" }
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

    /// A controlled input keeps fast keystrokes and takes JavaScript's answer;
    /// composition reaches JavaScript once committed; return submits and
    /// blurs; focus commands move focus; and a multiline input grows.
    @Test func textInputsReconcileEditsComposeFocusAndGrow() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try toolchain.copyApplication("input")
        let host = try ReactTestHost(
            bundle: .bytecode(at: try toolchain.bundle(application)), moduleName: "Input",
            size: Size(width: 320, height: 480))

        try await host.waitUntil("the inputs render") {
            host.text("value") == "value: " && host.textField("upper") != nil
                && host.textView("notes") != nil
        }
        let upper = try #require(host.textField("upper"))
        let notes = try #require(host.textView("notes"))

        // A press focuses the input, through TextInput's own focus command.
        try host.press("upper")
        try await host.waitUntil("the press focuses the input") {
            upper.isFocused && host.text("events")?.contains("focus") == true
        }

        // Keystrokes typed faster than the controlled input answers are all
        // kept, and JavaScript's uppercase answer replaces what was typed.
        for character in ["a", "b", "c"] { host.key(character) }
        try await host.waitUntil("JavaScript's answer applies") {
            upper.stringValue == "ABC" && host.text("value") == "value: ABC"
        }
        #expect(host.text("events")?.contains("key:a,key:b,key:c") == true)

        // An input method's composition reaches JavaScript once, committed.
        upper.setMarkedText("にほ", selectedRange: nil)
        upper.setMarkedText("にほん", selectedRange: nil)
        try await host.run(for: .milliseconds(200))
        #expect(host.text("value") == "value: ABC")
        upper.insertText("日本")
        try await host.waitUntil("the committed text reaches JavaScript") {
            host.text("value") == "value: ABC日本"
        }

        // Return submits a single-line input and blurs it.
        host.returnKey()
        try await host.waitUntil("return submits and blurs") {
            !upper.isFocused && host.text("events")?.hasSuffix("submit,blur") == true
        }

        // Focus and blur commands move NucleusUI focus.
        try host.press("focus-notes")
        try await host.waitUntil("focus() focuses the multiline input") { notes.isFocused }
        let singleLine = try #require(
            host.text("height").flatMap { Double($0.dropFirst("height: ".count)) })
        #expect(singleLine > 0)

        // A multiline input grows with its content and reports the size.
        notes.insertText("one\ntwo\nthree")
        try await host.waitUntil("the content size reaches JavaScript") {
            host.text("height").flatMap { Double($0.dropFirst("height: ".count)) }
                .map { $0 > singleLine * 2 } == true
        }
        #expect(notes.stringValue == "one\ntwo\nthree")
        let notesHost = try #require(host.hostView("notes"))
        #expect(notesHost.frame.height > 32)

        try host.press("blur-notes")
        try await host.waitUntil("blur() blurs the multiline input") { !notes.isFocused }
    }

    /// Nested text draws each run with its own style; a paragraph is drawn at
    /// the size Fabric measured, clamped or not; a press reaches the nested
    /// `Text` under it alone; and selected text copies to the pasteboard.
    @Test func paragraphsDrawWhatFabricMeasuredAndRouteSpanPresses() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try toolchain.copyApplication("text")
        let host = try ReactTestHost(
            bundle: .bytecode(at: try toolchain.bundle(application)), moduleName: "Text",
            size: Size(width: 320, height: 480))
        let textSystem = host.uiContext.services.textSystem

        try await host.waitUntil("the text renders") {
            host.text("pressed") == "pressed: none"
        }
        let mixed = try #require(host.hostView("mixed") as? ReactParagraphView)
        let fragments = try #require(mixed.paragraph?.fragments)
        #expect(fragments.map(\.text) == ["Plain ", "LINK"])
        let plain = fragments[0].style
        let link = fragments[1].style
        #expect(plain.font.weight == .regular)
        #expect(plain.color == Color(0, 0, 0, 1))
        #expect(!plain.underline)
        #expect(link.font.weight == .bold)
        #expect(link.color == Color(1, 0, 0, 1))
        #expect(link.underline)
        #expect(link.letterSpacing == 2)

        // Each paragraph's frame is the size Fabric measured; it draws the
        // same layout in it.
        func drawn(_ nativeID: String) throws -> (ReactParagraphView, TextLayout) {
            let view = try #require(host.hostView(nativeID) as? ReactParagraphView)
            let paragraph = try #require(view.paragraph)
            return (
                view,
                paragraph.layout(containerWidth: view.frame.size.width, textSystem: textSystem)
            )
        }
        for nativeID in ["mixed", "clamped", "unlimited"] {
            let (view, layout) = try drawn(nativeID)
            #expect(
                abs(layout.intrinsicSize.height - view.frame.size.height) <= 1,
                "\(nativeID): drawn \(layout.intrinsicSize.height), measured \(view.frame.size.height)"
            )
        }
        let (_, clamped) = try drawn("clamped")
        let (_, unlimited) = try drawn("unlimited")
        #expect(clamped.lines.count == 2)
        #expect(clamped.didExceedMaximumLineCount)
        #expect(unlimited.lines.count > 2)

        // A press on the nested span reaches its handler, not the outer one.
        let (_, mixedLayout) = try drawn("mixed")
        let linkRect = try #require(
            mixedLayout.selectionRects(forUTF16Range: 6..<10, in: textSystem).first?.rect)
        host.press(
            at: Point(
                x: linkRect.origin.x + linkRect.size.width / 2,
                y: linkRect.origin.y + linkRect.size.height / 2),
            in: mixed)
        try await host.waitUntil("the press reaches the span") {
            host.text("pressed") == "pressed: span"
        }
        let plainRect = try #require(
            mixedLayout.selectionRects(forUTF16Range: 0..<5, in: textSystem).first?.rect)
        host.press(
            at: Point(
                x: plainRect.origin.x + plainRect.size.width / 2,
                y: plainRect.origin.y + plainRect.size.height / 2),
            in: mixed)
        try await host.waitUntil("a press beside the span reaches the outer text") {
            host.text("pressed") == "pressed: outer"
        }

        // Dragging across a selectable paragraph selects its text, and the
        // copy shortcut puts the selection on the pasteboard.
        let (selectable, selectableLayout) = try drawn("selectable")
        let selected = try #require(
            selectableLayout.selectionRects(forUTF16Range: 0..<6, in: textSystem).first?.rect)
        host.drag(
            from: Point(x: selected.origin.x + 1, y: selected.origin.y + selected.size.height / 2),
            to: Point(
                x: selected.origin.x + selected.size.width - 1,
                y: selected.origin.y + selected.size.height / 2),
            in: selectable)
        #expect(selectable.selection == 0..<6)
        host.key("c", modifiers: [.command])
        try await host.run(for: .milliseconds(200))
        #expect(try await host.uiContext.services.pasteboard.readString() == "Select")
    }

    /// A bundled asset loads from beside the bundle, a `data:` URI from its
    /// own bytes, and a missing file fails; load events report pixel sizes,
    /// `Image.getSize` reads a header, and `Image.queryCache` sees a loaded
    /// image.
    @Test func imagesLoadReportTheirSizesAndFail() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try toolchain.copyApplication("image")
        let host = try ReactTestHost(
            bundle: .bytecode(at: try toolchain.bundle(application)), moduleName: "Images",
            size: Size(width: 320, height: 480))

        try await host.waitUntil("every image settles") {
            let events = host.text("events") ?? ""
            return events.contains("bundled:4x2") && events.contains("data:end")
                && events.contains("missing:end") && host.text("cached") == "cached: memory"
        }
        let events = try #require(host.text("events"))
        #expect(events.contains("data:start,data:3x5,data:end"))
        #expect(events.contains("missing:error,missing:end"))
        #expect(host.text("size") == "size: 3x5")
        let dot = try #require(host.imageView("data"))
        #expect(dot.loadState == .loaded)
        #expect(dot.contentMode == .contain)
        #expect(dot.resource?.pixelSize == Size(width: 3, height: 5))
        if case .failed = host.imageView("missing")?.loadState {
        } else {
            Issue.record("the missing image fails")
        }
    }

    /// A served application's assets come from the development server, over
    /// the runtime's network transport.
    @Test func aServedApplicationLoadsItsAssetsFromTheServer() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try toolchain.copyApplication("image")
        let server = try await toolchain.serve(application)
        let host = try ReactTestHost(server: server, moduleName: "Images")

        try await host.waitUntil("the served asset loads", timeout: .seconds(300)) {
            host.text("events")?.contains("bundled:4x2") == true
        }
        let swatch = try #require(host.imageView("bundled"))
        guard case .remote(let request) = swatch.source else {
            Issue.record("a served asset is a remote source")
            return
        }
        #expect(request.url.hasPrefix(server.origin.absoluteString))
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
        try await server.broadcast("reload")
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

    /// The counter with a row of buttons that call the development modules
    /// directly, a menu item that counts its presses, and the count of
    /// `toggleElementInspector` events.
    private func developmentCounter(_ toolchain: ReactTestToolchain) throws -> URL {
        let application = try toolchain.copyApplication("counter")
        try """
        import { useEffect, useState } from 'react';
        import {
          DevSettings,
          DeviceEventEmitter,
          Pressable,
          Text,
          TurboModuleRegistry,
          View,
          type TurboModule,
        } from 'react-native';

        interface DevSettingsSpec extends TurboModule {
          setHotLoadingEnabled(enabled: boolean): void;
          setProfilingEnabled(enabled: boolean): void;
          toggleElementInspector(): void;
        }
        interface DevMenuSpec extends TurboModule {
          show(): void;
        }
        const devSettings = TurboModuleRegistry.getEnforcing<DevSettingsSpec>('DevSettings');
        const devMenu = TurboModuleRegistry.getEnforcing<DevMenuSpec>('DevMenu');

        function Button({ id, onPress }: { id: string; onPress: () => void }) {
          return (
            <Pressable
              nativeID={id}
              style={{ width: 36, height: 20, backgroundColor: '#888' }}
              onPress={onPress}
            />
          );
        }

        export function DevTools() {
          const [inspector, setInspector] = useState(0);
          const [menuPresses, setMenuPresses] = useState(0);
          useEffect(() => {
            DevSettings.addMenuItem('Count menu presses', () => setMenuPresses((n) => n + 1));
            const subscription = DeviceEventEmitter.addListener('toggleElementInspector', () =>
              setInspector((n) => n + 1),
            );
            return () => subscription.remove();
          }, []);
          return (
            <View style={{ gap: 4 }}>
              <View style={{ flexDirection: 'row', gap: 4 }}>
                <Button id="refresh-off" onPress={() => devSettings.setHotLoadingEnabled(false)} />
                <Button id="refresh-on" onPress={() => devSettings.setHotLoadingEnabled(true)} />
                <Button id="inspector" onPress={() => devSettings.toggleElementInspector()} />
                <Button id="profile-on" onPress={() => devSettings.setProfilingEnabled(true)} />
                <Button id="profile-off" onPress={() => devSettings.setProfilingEnabled(false)} />
                <Button id="menu" onPress={() => devMenu.show()} />
                <Button id="log-error" onPress={() => console.error('Open the editor here')} />
              </View>
              <Text nativeID="inspector">{`inspector: ${inspector}`}</Text>
              <Text nativeID="menu-presses">{`menu presses: ${menuPresses}`}</Text>
            </View>
          );
        }

        """.write(
            to: application.appendingPathComponent("DevTools.tsx"), atomically: true,
            encoding: .utf8)
        let index = application.appendingPathComponent("index.tsx")
        try (try String(contentsOf: index, encoding: .utf8))
            .replacingOccurrences(
                of: "import { Greeting } from './Greeting';",
                with:
                    "import { DevTools } from './DevTools';\nimport { Greeting } from './Greeting';"
            )
            .replacingOccurrences(
                of: "      <Greeting />", with: "      <Greeting />\n      <DevTools />"
            )
            .write(to: index, atomically: true, encoding: .utf8)
        return application
    }

    @Test func everyDevelopmentSettingDoesWhatItNames() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try developmentCounter(toolchain)
        // The editor `/open-stack-frame` launches: a script recording what it
        // was asked to open.
        let editorLog = application.appendingPathComponent("editor.log")
        let editor = application.appendingPathComponent("editor.sh")
        try "#!/bin/sh\necho \"$@\" >> '\(editorLog.path)'\n".write(
            to: editor, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: editor.path)
        let server = try await toolchain.serve(
            application, environment: ["LAUNCH_EDITOR": editor.path])
        let host = try ReactTestHost(
            server: server, moduleName: "Counter", size: Size(width: 320, height: 480))

        try await host.waitUntil("the served counter renders", timeout: .seconds(300)) {
            host.text("count") == "count: 0"
        }

        // With Fast Refresh off, an edit waits; turning it on applies it.
        try host.press("refresh-off")
        try await host.waitUntil("Fast Refresh turns off") { !host.view.fastRefreshEnabled }
        let greeting = application.appendingPathComponent("Greeting.tsx")
        try (try String(contentsOf: greeting, encoding: .utf8))
            .replacingOccurrences(of: ">Hello<", with: ">Hello again<")
            .write(to: greeting, atomically: true, encoding: .utf8)
        try await host.run(for: .seconds(5))
        #expect(host.text("greeting") == "Hello")
        try host.press("refresh-on")
        try await host.waitUntil("turning Fast Refresh on applies the edit", timeout: .seconds(60))
        {
            host.text("greeting") == "Hello again"
        }
        try await host.waitUntil("the host log records the refresh") {
            host.log.contents.contains("Counter: Fast Refresh applied")
        }

        // A menu item the application added reports its press.
        host.view.showDeveloperMenu()
        let menu = try #require(host.view.developerMenu)
        #expect(menu.itemTitles.contains("Count menu presses"))
        menu.choose("Count menu presses")
        try await host.waitUntil("the menu item's handler runs") {
            host.text("menu-presses") == "menu presses: 1"
        }
        #expect(host.view.developerMenu == nil)

        // A profile is written into the view's development storage.
        let profiles = host.view.developmentStorage.appendingPathComponent("profiles")
        try? FileManager.default.removeItem(at: profiles)
        try host.press("profile-on")
        try await host.waitUntil("profiling starts") { host.view.isProfiling }
        try host.press("increment")
        try await host.run(for: .milliseconds(500))
        try host.press("profile-off")
        try await host.waitUntil("the profile is written") {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: profiles.path)) ?? []
            return files.contains { name in
                let size =
                    (try? FileManager.default.attributesOfItem(
                        atPath: profiles.appendingPathComponent(name).path)[.size] as? Int) ?? 0
                return name.hasSuffix(".cpuprofile") && size > 0
            }
        }
        #expect(host.log.contents.contains("Counter profile written to \(profiles.path)"))
        try? FileManager.default.removeItem(at: profiles)

        // LogBox opens a stack frame in the editor through the server.
        try host.press("log-error")
        try await host.waitUntil("LogBox shows the error's notification", timeout: .seconds(30)) {
            host.texts(in: host.surfaces[0]).contains { $0.contains("Open the editor here") }
        }
        try host.pressText(in: host.surfaces[0]) { $0.contains("Open the editor here") }
        try await host.waitUntil("LogBox shows its inspector", timeout: .seconds(30)) {
            host.surfaces.count == 2
                && host.texts(in: host.surfaces[1]).contains { $0.contains("DevTools.tsx") }
        }
        try host.pressText(in: host.surfaces[1]) { $0.contains("DevTools.tsx") }
        try await host.waitUntil("the server opens the frame in the editor", timeout: .seconds(30))
        {
            ((try? String(contentsOf: editorLog, encoding: .utf8)) ?? "").contains("DevTools.tsx")
        }
        try host.pressText(in: host.surfaces[1]) { $0 == "Minimize" }
        try await host.waitUntil("LogBox minimizes") { host.surfaces.count == 1 }

        // The inspector event reaches the application, and React Native's
        // inspector shows.
        try host.press("inspector")
        try await host.waitUntil("the application receives toggleElementInspector") {
            host.text("inspector") == "inspector: 1"
        }
        #expect(host.view.isElementInspectorShown)
        try await host.waitUntil("React Native's inspector shows") {
            host.texts(in: host.surfaces[0]).contains("Tap something to inspect it")
        }
    }

    @Test func theDeveloperMenuOpensByKeyServerAndJavaScriptAndDrivesEachItem() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try developmentCounter(toolchain)
        let server = try await toolchain.serve(application)
        let host = try ReactTestHost(
            server: server, moduleName: "Counter", size: Size(width: 320, height: 480))

        try await host.waitUntil("the served counter renders", timeout: .seconds(300)) {
            host.text("count") == "count: 0"
        }
        try await host.waitUntil("the application adds its menu item") {
            host.view.showDeveloperMenu()
            defer { host.view.developerMenu?.close() }
            return host.view.developerMenu?.itemTitles.contains("Count menu presses") == true
        }

        // Command-D opens it, and Escape closes it without choosing.
        #expect(host.window.makeFirstResponder(host.view))
        host.key("d", modifiers: [.command])
        let menu = try #require(host.view.developerMenu)
        #expect(
            menu.itemTitles
                == ["Reload", "Show Element Inspector", "Disable Fast Refresh", "Start Profiling"]
                + (ReactInspector.isAvailable ? ["Open DevTools"] : []) + ["Count menu presses"])
        _ = host.scene.dispatchEvent(Event(type: .keyDown, keyCode: .escape, characters: "\u{1b}"))
        #expect(host.view.developerMenu == nil)
        #expect(host.window.firstResponder === host.view)

        // The server's `devMenu` opens it; a press on an item chooses it.
        try await server.broadcast("devMenu")
        try await host.waitUntil("the server opens the menu") { host.view.developerMenu != nil }
        let item = try #require(
            host.view.developerMenu?.buttons.first { $0.title == "Count menu presses" })
        let bounds = item.bounds
        host.press(at: Point(x: bounds.size.width / 2, y: bounds.size.height / 2), in: item)
        try await host.waitUntil("the press chooses the item") {
            host.text("menu-presses") == "menu presses: 1"
        }

        // `DevMenu.show` opens it from JavaScript; Fast Refresh and profiling
        // items flip their setting and name the other state next time.
        try host.press("menu")
        try await host.waitUntil("JavaScript opens the menu") { host.view.developerMenu != nil }
        host.view.developerMenu?.choose("Disable Fast Refresh")
        #expect(!host.view.fastRefreshEnabled)
        try host.press("menu")
        try await host.waitUntil("JavaScript opens the menu again") {
            host.view.developerMenu != nil
        }
        host.view.developerMenu?.choose("Start Profiling")
        #expect(host.view.isProfiling)
        host.view.showDeveloperMenu()
        #expect(
            host.view.developerMenu?.itemTitles.prefix(4) == [
                "Reload", "Show Element Inspector", "Enable Fast Refresh", "Stop Profiling",
            ])
        host.view.developerMenu?.choose("Stop Profiling")
        #expect(!host.view.isProfiling)
        try? FileManager.default.removeItem(
            at: host.view.developmentStorage.appendingPathComponent("profiles"))

        // The inspector item shows React Native's inspector, and hides it.
        host.view.showDeveloperMenu()
        host.view.developerMenu?.choose("Show Element Inspector")
        try await host.waitUntil("the inspector shows") {
            host.texts(in: host.surfaces[0]).contains("Tap something to inspect it")
        }
        host.view.showDeveloperMenu()
        #expect(host.view.developerMenu?.itemTitles[1] == "Hide Element Inspector")
        host.view.developerMenu?.choose("Hide Element Inspector")
        try await host.waitUntil("the inspector hides") {
            !host.texts(in: host.surfaces[0]).contains("Tap something to inspect it")
        }

        // Reload remounts the surface; the Fast Refresh choice survives it.
        try host.press("increment")
        try await host.waitUntil("the press applies") { host.text("count") == "count: 1" }
        host.view.showDeveloperMenu()
        host.view.developerMenu?.choose("Reload")
        try await host.waitUntil("the reload remounts the application", timeout: .seconds(120)) {
            host.text("count") == "count: 0"
        }
        #expect(!host.view.fastRefreshEnabled)
    }

    @Test func theElementInspectorNamesAndHighlightsWhatIsPressed() async throws {
        let toolchain = try ReactTestToolchain.current()
        let application = try developmentCounter(toolchain)
        let server = try await toolchain.serve(application)
        let host = try ReactTestHost(
            server: server, moduleName: "Counter", size: Size(width: 320, height: 480))

        try await host.waitUntil("the served counter renders", timeout: .seconds(300)) {
            host.text("count") == "count: 0"
        }
        let button = try #require(host.hostView("increment"))
        let root = host.surfaces[0]
        let buttonFrame = button.convert(button.bounds, to: root)

        try host.press("inspector")
        try await host.waitUntil("the inspector shows") {
            host.texts(in: root).contains("Tap something to inspect it")
        }
        // The press goes to the inspector: the counter does not count it.
        try host.press("increment")
        try await host.waitUntil("the inspector names the pressed component") {
            host.texts(in: root).contains("Pressable")
        }
        #expect(host.text("count") == "count: 0")
        // Its highlight box sits on the button's frame.
        func boxes(_ view: View) -> [View] {
            let own =
                view !== button && view is ReactHostView
                && abs(view.convert(view.bounds, to: root).origin.x - buttonFrame.origin.x) < 0.5
                && abs(view.convert(view.bounds, to: root).origin.y - buttonFrame.origin.y) < 0.5
                && abs(view.bounds.size.width - buttonFrame.size.width) < 0.5
                && abs(view.bounds.size.height - buttonFrame.size.height) < 0.5
            return (own ? [view] : []) + view.subviews.flatMap(boxes)
        }
        #expect(!boxes(root).isEmpty)
    }

    /// The counter, with a press handler to break in and a button that logs
    /// and fetches the server's status, for React Native DevTools to read.
    private func devToolsCounter(_ toolchain: ReactTestToolchain) throws -> URL {
        let application = try toolchain.copyApplication("counter")
        try """
        import { useState } from 'react';
        import {
          AppRegistry,
          Pressable,
          Text,
          TurboModuleRegistry,
          View,
          type TurboModule,
        } from 'react-native';

        interface SourceCodeSpec extends TurboModule {
          getConstants(): { scriptURL: string };
        }
        const { scriptURL } =
          TurboModuleRegistry.getEnforcing<SourceCodeSpec>('SourceCode').getConstants();
        const origin = scriptURL.split('/').slice(0, 3).join('/');
        const marks: Record<string, string> = {};

        function Counter() {
          const [count, setCount] = useState(0);
          const [status, setStatus] = useState('');
          return (
            <View style={{ flex: 1, padding: 16, gap: 8 }}>
              <Pressable
                nativeID="increment"
                style={{ width: 120, height: 40, backgroundColor: '#3478f6' }}
                onPress={() => {
                  const step = 21;
                  marks.press = 'devtools-breakpoint';
                  setCount((value) => value + step - 20);
                }}
              >
                <Text nativeID="count">{`count: ${count}`}</Text>
              </Pressable>
              <Pressable
                nativeID="request"
                style={{ width: 120, height: 40, backgroundColor: '#888' }}
                onPress={() => {
                  console.log('devtools-console');
                  fetch(`${origin}/status`)
                    .then((response) => response.text())
                    .then(setStatus);
                }}
              />
              <Text nativeID="status">{`status: ${status}`}</Text>
            </View>
          );
        }

        AppRegistry.registerComponent('Counter', () => Counter);

        """.write(
            to: application.appendingPathComponent("index.tsx"), atomically: true,
            encoding: .utf8)
        return application
    }

    /// The served counter, rendered, and a protocol client on the page Metro
    /// lists for it.
    private func attachDevTools(
        _ toolchain: ReactTestToolchain, _ server: ReactTestServer, _ host: ReactTestHost
    ) async throws -> ReactDevToolsClient {
        try await host.waitUntil("the served counter renders", timeout: .seconds(300)) {
            host.text("count") == "count: 0"
        }
        let inspector = try #require(host.view.inspector)
        return try await ReactDevToolsClient.connect(
            to: try await toolchain.inspectorTarget(of: server, deviceID: inspector.deviceID))
    }

    @Test(.enabled(if: ReactInspector.isAvailable))
    func reactNativeDevToolsPausesAtABreakpointAndEvaluatesInThePausedFrame() async throws {
        let toolchain = try ReactTestToolchain.current()
        let server = try await toolchain.serve(try devToolsCounter(toolchain))
        let host = try ReactTestHost(server: server, moduleName: "Counter")
        let client = try await attachDevTools(toolchain, server, host)

        _ = try await client.call("Runtime.enable")
        _ = try await client.call("Debugger.enable")
        let script = try await client.event("Debugger.scriptParsed") {
            ($0["url"] as? String)?.contains("/index.bundle") == true
        }
        let scriptID = try #require(script["scriptId"] as? String)
        let source = try await client.call("Debugger.getScriptSource", ["scriptId": scriptID])
        let line = try #require(
            (source["scriptSource"] as? String)?
                .split(separator: "\n", omittingEmptySubsequences: false)
                .firstIndex { $0.contains("devtools-breakpoint") })
        _ = try await client.call(
            "Debugger.setBreakpoint", ["location": ["scriptId": scriptID, "lineNumber": line]])

        // A pause stops only the runtime's JavaScript thread: the main actor
        // keeps running the view, which shows the paused overlay.
        try host.press("increment")
        let paused = try await client.event("Debugger.paused")
        let frame = (paused["callFrames"] as? [[String: Any]])?.first ?? [:]
        #expect(frame[path: "location.lineNumber"] as? Int == line)
        let evaluated = try await client.call(
            "Debugger.evaluateOnCallFrame",
            ["callFrameId": frame["callFrameId"] as? String ?? "", "expression": "step * 2"])
        #expect(evaluated[path: "result.value"] as? Int == 42)
        try await host.waitUntil("the view shows the paused overlay") {
            host.view.pausedOverlay?.superview === host.view
        }
        #expect(host.text("count") == "count: 0")

        // Its Resume button resumes the runtime, and the overlay goes.
        try #require(host.view.pausedOverlay).resumeButton.performPress()
        try await host.waitUntil("the press applies once resumed") {
            host.text("count") == "count: 1"
        }
        try await host.waitUntil("the paused overlay goes") { host.view.pausedOverlay == nil }
    }

    @Test(.enabled(if: ReactInspector.isAvailable))
    func reactNativeDevToolsReadsTheConsoleAndTheNetwork() async throws {
        let toolchain = try ReactTestToolchain.current()
        let server = try await toolchain.serve(try devToolsCounter(toolchain))
        let host = try ReactTestHost(server: server, moduleName: "Counter")
        let client = try await attachDevTools(toolchain, server, host)

        _ = try await client.call("Runtime.enable")
        _ = try await client.call("Network.enable")
        try host.press("request")
        try await host.waitUntil("the request completes") {
            host.text("status") == "status: packager-status:running"
        }
        let console = try await client.event("Runtime.consoleAPICalled") {
            ($0["args"] as? [[String: Any]])?.first?["value"] as? String == "devtools-console"
        }
        #expect(console["type"] as? String == "log")
        let request = try await client.event("Network.requestWillBeSent") {
            ($0[path: "request.url"] as? String)?.hasSuffix("/status") == true
        }
        let requestID = try #require(request["requestId"] as? String)
        let response = try await client.event("Network.responseReceived") {
            $0["requestId"] as? String == requestID
        }
        #expect(response[path: "response.status"] as? Int == 200)
        _ = try await client.event("Network.loadingFinished") {
            $0["requestId"] as? String == requestID
        }
        let body = try await client.call("Network.getResponseBody", ["requestId": requestID])
        #expect(body["body"] as? String == "packager-status:running")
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
