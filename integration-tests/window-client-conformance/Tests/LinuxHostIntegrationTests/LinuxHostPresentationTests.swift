internal import DmaBufLayout
import NucleusGraphics
#if os(Linux)
import Foundation
import Glibc
import CompositorRenderRuntime
import CompositorServer
import CompositorServerTypes
import CompositorWaylandRuntime
import NucleusConfig
import NucleusDiagnostics
import RenderServerTestSupport
import Renderer
import Testing

/// What draws an application's windows.
enum WindowRenderer: CaseIterable { case graphite, native }

/// Launches a real `@main` application through `App.main()` against the
/// compositor's Wayland runtime and holds it to the Linux host contract: its
/// scene becomes an xdg-shell toplevel, the compositor's configure and
/// fractional scale reach its window, frames run, and SIGTERM ends it
/// cleanly. The application is a separate process because Wayland's
/// connection setup and Vulkan's swapchain creation block on the compositor,
/// which this process serves.
@MainActor
@Suite(.serialized)
struct LinuxHostPresentationTests {
    /// Check the decoded image and keyboard selection in the ordinary Linux
    /// application host without instrumentation in the application.
    @Test func gpuDRM_listPresentsImageAndKeyboardSelection() throws {
        let app = try LaunchedApp(test: self, executable: "ListPresentationFixture")
        app.fixture.desktop.wayland.declareVirtualDevices(
            pointer: true, keyboard: true, touch: false)
        var lastPixel: [UInt8] = []
        var nextSample: UInt64 = 0
        var found = false
        app.run(until: { found }) {
            app.serve()
            let now = monotonicNanoseconds()
            guard now >= nextSample,
                let window = app.fixture.desktop.server.windows.windows.first(where: {
                    $0.title == "List presentation"
                })
            else { return }
            nextSample = now + 100_000_000
            let rect = window.contentRect(forFrameRect: window.frame)
            guard let capture = app.fixture.capture(outputID: 7) else { return }
            let width = rect.width
            let page = max(260, min(720, width - 48))
            let x = Int(((Double(rect.x) + (width + page) / 2 - 37) * 1.5).rounded())
            let y = Int(((Double(rect.y) + 86) * 1.5).rounded())
            guard x >= 0, x < capture.width, y >= 0, y < capture.height else { return }
            let offset = (y * capture.width + x) * 4
            lastPixel = Array(capture.pixels[offset..<(offset + 4)])
            found = lastPixel[2] > 220 && lastPixel[1] > 140 && lastPixel[0] < 165
        }
        if found { checkListNavigation(app) }
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()
        #expect(found, "Missing sunset thumbnail, BGRA \(lastPixel)\n\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// Exercise the shared application renderer with both standalone
    /// window policy and the layer role used by the shell.
    @Test(arguments: ["window", "layer"], WindowRenderer.allCases)
    func gpuDRM_renderOwnersRecoverFromIndependentStalls(
        _ role: String, drawnBy renderer: WindowRenderer
    ) throws {
        let app = try LaunchedApp(
            test: self, executable: "WindowClientReleaseFixture", drawnBy: renderer,
            environment: ["NUCLEUS_RENDER_ROLE=\(role)"])
        let wayland = app.fixture.desktop.wayland
        wayland.declareVirtualDevices(pointer: true, keyboard: true, touch: false)
        var sent = Set<String>()
        app.run(until: { app.exitStatus != nil }) {
            app.serve()
            for stage in ["recording", "retirement"]
            where !sent.contains(stage) && app.transcript.contains("held " + stage) {
                let events = app.fixture.desktop.server.events
                let x = stage == "recording" ? 960.0 : 965.0
                let y = role == "layer" ? 20.0 : 540.0
                let dx = (x - events.cursorX).bitPattern
                let dy = (y - events.cursorY).bitPattern
                wayland.dispatchInputEvent(
                    WireEventRecord(
                        kind: .mouseMoved,
                        timestampNs: app.fixture.nowNs, x: x, y: y, data0: dx, data1: dy,
                        data2: dx, data3: dy), pointerFrame: true)
                sent.insert(stage)
            }
        }
        let transcript = app.finish()
        #expect(sent.count == 2 && transcript.contains("render gate passed"), "\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// An animation whose steps draw nothing new keeps its frames coming
    /// while the application's own actor is held.
    @Test(arguments: WindowRenderer.allCases)
    func gpuDRM_anUnchangedAnimationKeepsTickingWithoutTheUI(
        drawnBy renderer: WindowRenderer
    ) throws {
        let app = try LaunchedApp(
            test: self, executable: "WindowClientReleaseFixture", drawnBy: renderer,
            environment: ["NUCLEUS_RENDER_ROLE=still"])
        app.run(until: { app.exitStatus != nil }) { app.serve() }
        let transcript = app.finish()
        let passed = transcript.contains("render gate passed")
        #expect(passed, "\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// A window that repairs its reused buffers shows what one drawn whole
    /// would: the last square and none of those before it.
    @Test(arguments: WindowRenderer.allCases)
    func gpuDRM_repairedBuffersKeepNoEarlierFrame(drawnBy renderer: WindowRenderer) throws {
        let app = try LaunchedApp(
            test: self, executable: "WindowClientReleaseFixture", drawnBy: renderer,
            environment: ["NUCLEUS_RENDER_ROLE=sparse"])
        app.run(until: {
            app.exitStatus != nil || app.transcript.contains("sparse edits shown")
        }) { app.serve() }
        // Let the last commit reach the output.
        let settled = monotonicNanoseconds() + 500_000_000
        app.run(until: { app.exitStatus != nil || monotonicNanoseconds() > settled }) {
            app.serve()
        }
        let window = app.fixture.desktop.server.windows.windows.first {
            $0.title == "Sparse edits"
        }
        let rect = window.map { $0.contentRect(forFrameRect: $0.frame) }
        let capture = app.fixture.capture(outputID: 7)
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()
        let area = try #require(rect, "no window:\n\(transcript)")
        let shown = try #require(capture)
        // The output's scale is 1.5. Sample the middle of each cell.
        var stale: [String] = []
        for row in 0..<10 {
            for column in 0..<13 {
                let x = Int(((Double(area.x) + Double(column * 24 + 12)) * 1.5).rounded())
                let y = Int(((Double(area.y) + Double(row * 24 + 12)) * 1.5).rounded())
                let value = Int(shown.pixels[(y * shown.width + x) * 4])
                let expected = column == 12 && row == 9 ? 89 : 64
                if abs(value - expected) > 2 { stale.append("(\(column), \(row)): \(value)") }
            }
        }
        #expect(stale.isEmpty, "cells not as last drawn: \(stale)\n\(transcript)")
        try expectCleanExit(app, transcript)
    }

    private func checkListNavigation(_ app: LaunchedApp) {
        guard
            let window = app.fixture.desktop.server.windows.windows.first(where: {
                $0.title == "List presentation"
            })
        else { Issue.record("List presentation closed before navigation"); return }
        let rect = window.contentRect(forFrameRect: window.frame)
        let wayland = app.fixture.desktop.wayland
        let now = app.fixture.nowNs
        let x = Double(rect.x) + rect.width / 2
        let y = Double(rect.y) + 165
        let events = app.fixture.desktop.server.events
        let dx = (x - events.cursorX).bitPattern
        let dy = (y - events.cursorY).bitPattern
        wayland.dispatchInputEvent(
            WireEventRecord(
                kind: .mouseMoved, timestampNs: now,
                x: x, y: y, data0: dx, data1: dy, data2: dx, data3: dy), pointerFrame: true)
        for down in [true, false] {
            wayland.dispatchInputEvent(
                WireEventRecord(
                    kind: down ? .leftMouseDown : .leftMouseUp,
                    timestampNs: now, x: x, y: y, data0: 0x110, data1: 1), pointerFrame: true)
        }
        func key(_ code: UInt64) {
            for down in [true, false] {
                wayland.dispatchInputEvent(
                    WireEventRecord(
                        kind: down ? .keyDown : .keyUp,
                        timestampNs: app.fixture.nowNs, data0: code, data2: down ? 1 : 0),
                    pointerFrame: false)
            }
        }
        // The selection must move between rows
        // after passing through the virtual seat and real Wayland client.
        func checkSelection(_ rowY: Double) {
            let deadline = monotonicNanoseconds() + 5_000_000_000
            var next: UInt64 = 0
            var pixel: [UInt8] = []
            var selected = false
            app.run(until: { selected || monotonicNanoseconds() >= deadline }) {
                app.serve()
                let time = monotonicNanoseconds()
                guard time >= next else { return }
                next = time + 100_000_000
                guard let capture = app.fixture.capture(outputID: 7) else { return }
                let sx = Int(x * 1.5)
                let sy = Int((Double(rect.y) + rowY) * 1.5)
                guard (0..<capture.width).contains(sx), (0..<capture.height).contains(sy) else {
                    return
                }
                let offset = (sy * capture.width + sx) * 4
                pixel = Array(capture.pixels[offset..<(offset + 4)])
                selected = pixel[2] < 40 && pixel[1] > 70 && pixel[0] > 70
            }
            #expect(
                selected,
                "Expected selection at \(rowY), BGRA \(pixel), window \(rect), \(app.transcript)")
        }
        key(15)  // Tab from the editor to the list.
        key(107)  // End
        let bottom = min(340 + 12 * 60, rect.height - 24)
        checkSelection(bottom - 12)
        key(103)  // Up
        checkSelection(bottom - 72)
        key(102)  // Home
        checkSelection(388)
    }

    /// The window client presents only through a GPU whose DRM node the
    /// compositor names as its dma-buf main device, so this runs on the
    /// provisioned render node.
    @Test func gpuDRM_anAppPresentsAScaledToplevelAndExitsOnTermination() throws {
        let app = try LaunchedApp(test: self)
        var terminated = false
        app.run(until: { app.exitStatus != nil }) {
            // The output presents every client buffer each pass, as a
            // compositor at the output's refresh would, entering the window
            // on the output and completing its frame callbacks.
            app.serve()
            // Terminate once the window has rendered at the output's scale,
            // which arrives with its first presentation on the output.
            if !terminated, frameLines(app.transcript).last?.scale == 1.5 {
                app.terminate()
                terminated = true
            }
        }
        let transcript = app.finish()

        let frames = frameLines(transcript)
        let last = try #require(frames.last, "\(transcript)")
        #expect(last.width > 0 && last.height > 0, "\(transcript)")
        #expect(
            last.scale == 1.5,
            "the window did not render at the output's scale:\n\(transcript)")
        // Frames run on the main actor, between the host loop's reactor
        // waits; the main run loop keeps every one on the main thread, as
        // AppKit's does on macOS.
        let framesOffMainThread = frames.filter { !$0.isOnMainThread }.count
        #expect(
            framesOffMainThread == 0,
            "main-actor work ran off the main thread:\n\(transcript)")
        #expect(terminated, "\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// A compositor that stops showing the window stops its frames, and the
    /// application keeps serving its loop: SIGTERM arrives through the same
    /// reactor wait as its Wayland events and ends it cleanly.
    @Test func gpuDRM_withheldFrameCallbacksStopFramesWithoutBlockingTheApp() throws {
        let app = try LaunchedApp(test: self)
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.serve()
        }
        let shownFrames = frameLines(app.transcript).count
        try #require(shownFrames > 0, "\(app.transcript)")

        // Withhold every frame callback for half a second.
        let withheldUntil = monotonicNanoseconds() + 500_000_000
        app.run(until: { monotonicNanoseconds() >= withheldUntil }) {}
        let withheldFrames = frameLines(app.transcript).count - shownFrames
        // The callback a last presentation completed may still render one
        // frame; nothing completes the request that frame carries.
        #expect(
            withheldFrames <= 1,
            "the app rendered \(withheldFrames) frames with no frame callbacks:\n\(app.transcript)")

        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        try expectCleanExit(app, app.finish())
    }

    /// A task adds a view to an idle window. Dispatch releases the task
    /// without sending input or a Wayland frame callback. The request
    /// itself must end the host loop's wait.
    @Test func gpuDRM_aViewATaskAddsToAnIdleWindowDraws() throws {
        let bus = try SilentSessionBus()
        defer { withExtendedLifetime(bus) {} }
        let app = try LaunchedApp(
            test: self,
            environment: [
                "NUCLEUS_FIXTURE_LATE_VIEW=1", "AT_SPI_BUS_ADDRESS=",
                "DBUS_SESSION_BUS_ADDRESS=\(bus.address)",
            ])
        // Show the window and complete its frame callbacks, then go quiet, as
        // a compositor does with nothing to repaint.
        // The toplevel exists before the renderer has presented any buffer.
        // Start the quiet period only after the first commit has mapped it.
        let mapped = {
            app.fixture.desktop.server.windows.windows.contains { $0.committedLogicalSize.w > 1 }
        }
        app.run(until: mapped) { app.serve() }
        try #require(mapped(), "\(app.transcript)")
        let settled = monotonicNanoseconds() + 500_000_000
        app.run(until: { monotonicNanoseconds() >= settled }) { app.serve() }
        try #require(!app.transcript.contains("adding late view"), "\(app.transcript)")
        try app.finishLoading()
        app.run(until: { app.transcript.contains("adding late view") }) {}
        try #require(app.transcript.contains("adding late view"), "\(app.transcript)")

        let drawnBy = monotonicNanoseconds() + 10_000_000_000
        app.run(until: {
            !frameLines(app.transcript, window: "late").isEmpty
                || monotonicNanoseconds() >= drawnBy
        }) {}
        // Read before terminating: the signal would end the wait too.
        let drew = !frameLines(app.transcript, window: "late").isEmpty

        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()
        #expect(drew, "the added view never drew:\n\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// Each presentation permits at most one more frame. The first
    /// callback may already be pending at the start of observation.
    @Test func gpuDRM_presentationsBoundAnimatingFrames() throws {
        let app = try LaunchedApp(test: self)
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.serve()
        }
        let firstFrames = frameLines(app.transcript).count

        var presentations = 0
        app.run(until: { frameLines(app.transcript).count >= firstFrames + 20 }) {
            if app.serve() { presentations += 1 }
        }
        let frames = frameLines(app.transcript).count - firstFrames
        #expect(
            frames <= presentations + 1,
            "\(frames) frames for \(presentations) presentations:\n\(app.transcript)")
        #expect(frames >= 20, "\(app.transcript)")
        print("animating window frames \(frames) presentations \(presentations)")

        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        try expectCleanExit(app, app.finish())
    }

    /// An animating window draws every frame into a buffer the compositor has
    /// released, keeps at most three buffers of its size, and allocates each
    /// in a format and modifier the compositor advertised.
    @Test func gpuDRM_anAnimatingWindowDrawsOnlyIntoReleasedBuffers() throws {
        var transcript = ""
        var app: LaunchedApp?
        let compositorLog = try capturingCompositorLog {
            let launched = try LaunchedApp(test: self)
            app = launched
            launched.run(until: { frameLines(launched.transcript).count >= 120 }) {
                launched.serve()
            }
            launched.terminate()
            launched.run(until: { launched.exitStatus != nil }) { launched.serve() }
            transcript = launched.finish()
        }
        let launched = try #require(app)
        #expect(frameLines(transcript).count >= 120, "\(transcript)")
        #expect(!compositorLog.contains("before its release point"), "\(compositorLog)")

        let allocated = allocations(transcript)
        #expect(!allocated.isEmpty, "\(transcript)")
        let perSize = Dictionary(grouping: allocated, by: \.size).mapValues(\.count)
        #expect(perSize.values.allSatisfy { $0 <= 3 }, "\(perSize)")
        let advertised = try #require(launched.fixture.desktop.server.primaryRenderDevice)
            .sampledFormats
        for allocation in allocated {
            #expect(
                advertised.contains(
                    RenderDmabufFormat(format: allocation.format, modifier: allocation.modifier)),
                "\(allocation) is not among the compositor's formats")
        }
        try expectCleanExit(launched, transcript)
    }

    /// Every frame samples its animations at a presentation on the grid the
    /// compositor's feedback reports.
    @Test func gpuDRM_framesSampleAtPresentationsOnTheFeedbackGrid() throws {
        let app = try LaunchedApp(test: self)
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.serve()
        }
        // Each presentation reports the output's refresh interval.
        let refresh = try #require(app.fixture.desktop.outputs.states.first?.refreshIntervalNs)
        // The output's vblanks lie on its grid from the backend's start.
        let grid = app.fixture.backend.startNs
        let firstOnGrid = frameLines(app.transcript).count
        app.run(until: { frameLines(app.transcript).count >= firstOnGrid + 11 }) {
            app.serve()
        }
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()

        // The first frame after the grid starts may still aim at the old
        // feedback; every later one samples a presentation on the grid.
        let samples = frameLines(transcript).dropFirst(firstOnGrid + 1).map(\.time)
        #expect(samples.count >= 10, "\(transcript)")
        let offGrid = samples.filter { $0 < grid || ($0 - grid) % refresh != 0 }
        #expect(offGrid.isEmpty, "samples off the grid \(offGrid):\n\(transcript)")
        try expectCleanExit(app, transcript)
    }

    @Test func gpuDRM_liveWindowChangesCadenceWithoutRestarting() async throws {
        let app = try LaunchedApp(
            test: self,
            primary: VirtualOutputBackend.Output(
                id: 7, name: "DP-1", pixelWidth: 2880, pixelHeight: 1620,
                otherModes: [.init(pixelWidth: 2880, pixelHeight: 1620, refreshMhz: 120_000)],
                adaptiveSyncCapable: true))
        app.run(until: { frameLines(app.transcript).count >= 5 }) { app.serve() }
        for (hz, variable) in [(60, false), (120, false), (120, true), (60, false)] {
            let outputs = app.fixture.desktop.outputs
            let request = OutputConfigurationRequest(
                outputID: 7, enabled: true,
                mode: OutputMode(width: 2880, height: 1620, refresh: Double(hz)),
                adaptiveSync: variable)
            let change = Task.immediate { await outputs.apply([request]) }
            // A changed mode waits for the old one's last flip, and takes no
            // more frames until it applied.
            app.run(until: { app.fixture.backend.nextFlipNs() == nil }) { app.serve() }
            outputs.retryDraining()
            try #require(await change.value == .succeeded)
            let display = try #require(app.fixture.desktop.server.layout.display(id: 7))
            let period = UInt64((1e9 / Double(hz)).rounded())
            let first = frameLines(app.transcript).count
            var flips: [UInt64] = []
            // The usual 2 ms polling sleep can skip the repaint deadline
            // at 120 Hz. Poll more finely here only.
            app.run(
                until: { flips.count >= 10 && frameLines(app.transcript).count >= first + 13 },
                pollMicroseconds: 250
            ) {
                app.serve()
                if let flip = display.clock.lastFlipNs, flips.last != flip { flips.append(flip) }
            }
            let frames = frameLines(app.transcript).dropFirst(first + 3)
            #expect(frames.count >= 10)
            #expect(flips.count >= 10)
            #expect(app.fixture.backend.adaptiveSyncEnabled(outputID: 7) == variable)
            #expect(frames.allSatisfy { $0.interval == (variable ? 0 : period) })
            for (a, b) in zip(frames, frames.dropFirst()) {
                #expect(b.callback > a.callback)
                if !variable {
                    #expect(b.time >= a.time && (b.time - a.time) % period == 0)
                }
            }
            for (a, b) in zip(flips.dropFirst(), flips.dropFirst(2)) {
                try #require(b > a)
                #expect(b - a >= period)
                if !variable { #expect((b - a) % period == 0) }
            }
        }
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        try expectCleanExit(app, app.finish())
    }

    /// Read the application's copy independently of compositor capture.
    @Test func gpuDRM_launchCheckCapturesThePresentedWindow() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let result = directory.appendingPathComponent("result")
        let app = try LaunchedApp(
            test: self,
            environment: [
                "NUCLEUS_LAUNCH_DIRECTORY=\(directory.path)", "NUCLEUS_LAUNCH_CAPTURE=1",
            ])
        app.run(until: { files.fileExists(atPath: result.path) }) { app.serve() }
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        try expectCleanExit(app, app.finish())
        let report = try String(contentsOf: result, encoding: .utf8)
        try #require(report == "presented")
        let data = try Data(contentsOf: directory.appendingPathComponent("bgra"))
        let end = try #require(data.firstIndex(of: 10))
        let size = String(decoding: data[..<end], as: UTF8.self)
            .split(separator: " ").compactMap { Int($0) }
        try #require(size.count == 2 && size[0] > 0 && size[1] > 0)
        try #require(data.count - end - 1 == size[0] * size[1] * 4)
        let offset = end + 1 + 4 * (size[0] * (3 * size[1] / 4) + size[0] / 2)
        let background = data[offset..<(offset + 4)].map(Int.init)
        #expect(zip(background, [77, 51, 26, 255]).allSatisfy { abs($0 - $1) <= 3 })
    }

    /// The application's window reaches its output's pixels at scale 1.5:
    /// its background fills the middle of its content, and the marker it
    /// draws 64 points square at (16 + frames % 32, 16) covers the logical
    /// point (60, 48) of its content in every frame.
    @Test(arguments: WindowRenderer.allCases)
    func gpuDRM_anAppWindowsPixelsReadBackFromItsOutput(
        drawnBy renderer: WindowRenderer
    ) throws {
        let app = try LaunchedApp(test: self, drawnBy: renderer)
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.serve()
        }
        // Frames drawn at the new scale, presented over a second so the
        // window has opened and settled.
        var presentations = 0
        app.run(until: { presentations >= 60 }) {
            if app.serve() { presentations += 1 }
        }
        let window = try #require(
            app.fixture.desktop.server.windows.windows.first {
                $0.title == "Linux host fixture"
            })
        // The window has settled, so it shows at its frame; its content is
        // the frame without the titlebar.
        let content = window.contentRect(forFrameRect: window.frame)
        let capture = try #require(app.fixture.capture(outputID: 7))
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()

        func pixel(atLogical x: Double, _ y: Double) -> [Int] {
            let column = Int(((content.x + x) * 1.5).rounded())
            let row = Int(((content.y + y) * 1.5).rounded())
            let offset = (row * capture.width + column) * 4
            return capture.pixels[offset..<(offset + 4)].map(Int.init)
        }
        func matches(_ actual: [Int], _ rgb: (Double, Double, Double)) -> Bool {
            let expected = [rgb.2, rgb.1, rgb.0].map { Int(($0 * 255).rounded()) }
            return zip(actual.prefix(3), expected).allSatisfy { abs($0 - $1) <= 3 }
        }
        let background = pixel(
            atLogical: content.width / 2, content.height * 3 / 4)
        #expect(matches(background, (0.1, 0.2, 0.3)), "background \(background)")
        let marker = pixel(atLogical: 60, 48)
        #expect(matches(marker, (0.9, 0.5, 0.1)), "marker \(marker)")
        try expectCleanExit(app, transcript)
    }

    /// An application's text, image, curves, gradient and shadowed card look
    /// the same from either renderer, in buffers repaired while they moved.
    @Test func gpuDRM_anAppsContentLooksTheSameFromEitherRenderer() throws {
        let windows = try WindowRenderer.allCases.map { try restingContent(drawnBy: $0) }
        #expect(windows[0].width == windows[1].width && windows[0].height == windows[1].height)
        try #require(windows[0].pixels.count == windows[1].pixels.count)
        // The content is there, not two empty windows.
        #expect(Set(windows[0].pixels.map { $0 / 8 }).count > 20)
        var differences: [Int: Int] = [:]
        var furthest = (0, 0, 0)
        for at in stride(from: 0, to: windows[0].pixels.count, by: 4) {
            let most =
                (at..<(at + 4)).map {
                    abs(Int(windows[0].pixels[$0]) - Int(windows[1].pixels[$0]))
                }.max() ?? 0
            guard most > 0 else { continue }
            differences[most, default: 0] += 1
            let index = at / 4
            if most > furthest.2 {
                furthest = (index % windows[0].width, index / windows[0].width, most)
            }
        }
        #expect(
            furthest.2 <= 2,
            "furthest at (\(furthest.0), \(furthest.1)), pixels by difference: \(differences.sorted { $0.key < $1.key })"
        )
    }

    /// The content window's pixels once nothing in it moves, without the edges
    /// that the desktop rounds.
    private func restingContent(
        drawnBy renderer: WindowRenderer
    ) throws -> (width: Int, height: Int, pixels: [UInt8]) {
        let app = try LaunchedApp(
            test: self, drawnBy: renderer, environment: ["NUCLEUS_FIXTURE_CONTENT=1"])
        app.run(until: { app.transcript.contains("content rests") }) { app.serve() }
        // Let the window open fully and its last commit reach the output.
        let settled = monotonicNanoseconds() + 1_000_000_000
        app.run(until: { monotonicNanoseconds() > settled }) { app.serve() }
        let window = app.fixture.desktop.server.windows.windows.first {
            $0.title == "Linux host fixture"
        }
        let rect = window.map { $0.contentRect(forFrameRect: $0.frame) }
        let capture = app.fixture.capture(outputID: 7)
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()
        try expectCleanExit(app, transcript)
        #expect(transcript.contains("content rests"), "\(transcript)")
        let area = try #require(rect, "no window:\n\(transcript)")
        let shown = try #require(capture)
        func pixels(_ points: Double) -> Int { Int((points * 1.5).rounded()) }
        let (left, right) = (pixels(area.x + 16), pixels(area.x + area.width - 16))
        let (top, bottom) = (pixels(area.y + 16), pixels(area.y + area.height - 16))
        var content: [UInt8] = []
        for row in top..<bottom {
            let start = (row * shown.width + left) * 4
            content += shown.pixels[start..<(start + (right - left) * 4)]
        }
        return (right - left, bottom - top, content)
    }

    /// A window samples the presentations of the output it is on. Its
    /// neighbor presents half a refresh out of phase, and no frame lands on
    /// the neighbor's grid.
    @Test func gpuDRM_aWindowFollowsTheOutputItIsOnAndNotItsNeighbor() throws {
        let app = try LaunchedApp(
            test: self,
            neighbor: VirtualOutputBackend.Output(
                id: 8, name: "HDMI-A-1", pixelWidth: 1920, pixelHeight: 1080,
                phaseOffsetNs: 8_333_333))
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) {
            app.serve()
        }
        let refresh = try #require(
            app.fixture.desktop.outputs.states.first { $0.id == 7 }?.refreshIntervalNs)
        let grid = app.fixture.backend.startNs
        let firstOnGrid = frameLines(app.transcript).count
        app.run(until: { frameLines(app.transcript).count >= firstOnGrid + 11 }) {
            app.serve()
        }
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()

        let samples = frameLines(transcript).dropFirst(firstOnGrid + 1).map(\.time)
        #expect(samples.count >= 10, "\(transcript)")
        let offGrid = samples.filter { $0 < grid || ($0 - grid) % refresh != 0 }
        #expect(offGrid.isEmpty, "samples off the window's output grid \(offGrid):\n\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// A scale change applied through the output topology owner reaches the
    /// window as its new preferred scale, and the output keeps its mode.
    /// The new scale reallocates the window's buffers while the compositor
    /// still shows the old ones, which the window never draws into again.
    @Test func gpuDRM_aScaleChangeReachesTheWindowWithoutAModeset() throws {
        var app: LaunchedApp?
        var transcript = ""
        let compositorLog = try capturingCompositorLog {
            let launched = try LaunchedApp(test: self)
            app = launched
            launched.run(until: { frameLines(launched.transcript).last?.scale == 1.5 }) {
                launched.serve()
            }
            let modesets = launched.fixture.backend.modesets[7]
            launched.fixture.desktop.changeOutputs { outputs in
                #expect(
                    await outputs.apply([
                        OutputConfigurationRequest(outputID: 7, enabled: true, scale: 2)
                    ]) == .succeeded)
            }
            launched.run(until: { frameLines(launched.transcript).last?.scale == 2 }) {
                launched.serve()
            }
            #expect(launched.fixture.backend.modesets[7] == modesets)
            // Frames at the new size while the old buffers retire.
            let resized = frameLines(launched.transcript).count
            launched.run(until: { frameLines(launched.transcript).count >= resized + 30 }) {
                launched.serve()
            }
            launched.terminate()
            launched.run(until: { launched.exitStatus != nil }) { launched.serve() }
            transcript = launched.finish()
        }
        #expect(frameLines(transcript).last?.scale == 2, "\(transcript)")
        // An 800x600 window at 1.5x, then at 2x.
        let sizes = Set(allocations(transcript).map(\.size))
        #expect(sizes.isSuperset(of: ["1200x900", "1600x1200"]), "\(sizes)\n\(transcript)")
        #expect(!compositorLog.contains("before its release point"), "\(compositorLog)")
        try expectCleanExit(try #require(app), transcript)
    }

    /// A window the compositor stops showing stops rendering while the
    /// application keeps presenting its other window.
    @Test func gpuDRM_aHiddenWindowStopsWhileItsSiblingKeepsPresenting() throws {
        let app = try LaunchedApp(
            test: self, environment: ["NUCLEUS_FIXTURE_SECOND_WINDOW=1"])
        app.run(until: {
            frameLines(app.transcript, window: "first").last?.scale == 1.5
                && frameLines(app.transcript, window: "second").last?.scale == 1.5
        }) {
            app.serve()
        }
        // A window minimizes once its first frame has mapped it.
        var minimized = false
        app.run(until: { minimized }) {
            app.serve()
            minimized = app.fixture.setMinimized(
                true, windowTitled: "Linux host fixture second")
        }
        try #require(minimized, "\(app.transcript)")
        // One presentation applies the minimize; the second window's last
        // shown frame may still render once.
        var applied = false
        app.run(until: { applied }) { applied = app.serve() }
        let firstBefore = frameLines(app.transcript, window: "first").count
        let secondBefore = frameLines(app.transcript, window: "second").count

        var presentations = 0
        app.run(until: { frameLines(app.transcript, window: "first").count >= firstBefore + 10 }) {
            if app.serve() { presentations += 1 }
        }
        let firstFrames = frameLines(app.transcript, window: "first").count - firstBefore
        let secondFrames = frameLines(app.transcript, window: "second").count - secondBefore
        #expect(
            secondFrames <= 1,
            "the hidden window rendered \(secondFrames) frames:\n\(app.transcript)")
        #expect(firstFrames >= 10, "\(app.transcript)")
        print("visible window frames \(firstFrames) presentations \(presentations)")

        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        try expectCleanExit(app, app.finish())
    }

    /// Orders in which the release fixture drops a window, a popup, a
    /// subsurface, a layer surface, a session lock and its lock surface, the
    /// swapchain over each surface, and the desktop host: the host first and last, each surface before and after
    /// its swapchain, and a parent window before its children.
    nonisolated static let releaseOrders = [
        "host,window,popup,subsurface,layer,lock,lockSurface,"
            + "windowOutput,popupOutput,subsurfaceOutput,layerOutput,lockOutput",
        "lockOutput,windowOutput,popupOutput,subsurfaceOutput,layerOutput,"
            + "lockSurface,lock,layer,subsurface,popup,window,host",
        "window,windowOutput,lock,host,popupOutput,popup,subsurface,lockSurface,"
            + "layerOutput,subsurfaceOutput,lockOutput,layer",
        "layer,lockSurface,layerOutput,popup,subsurfaceOutput,window,host,lockOutput,"
            + "subsurface,popupOutput,lock,windowOutput",
    ]

    /// Every object owns what it was made from, so releasing a window
    /// client's surfaces, their swapchains, and the host in any order reaches
    /// no destroyed parent: the validation layer reports no error, and the
    /// compositor posts no protocol error.
    @Test(arguments: releaseOrders, WindowRenderer.allCases)
    func gpuDRM_windowClientSurfacesReleaseInAnyOrder(
        _ order: String, drawnBy renderer: WindowRenderer
    ) throws {
        let app = try LaunchedApp(
            test: self, executable: "WindowClientReleaseFixture", drawnBy: renderer,
            environment: ["NUCLEUS_RELEASE_ORDER=\(order)"])
        app.run(until: { app.exitStatus != nil }) { app.serve() }
        let transcript = app.finish()
        #expect(
            transcript.contains("released \(order) validation=0 protocol=0"), "\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// A window holds what it draws: its frames are standard range until a
    /// Display P3 color appears, extended from the frame that draws it, and
    /// standard again once the color is gone. Its swapchain presents
    /// half-float for the extended frames where the driver's Wayland WSI
    /// offers a half-float format, and says it clips them where it does not.
    @Test(arguments: WindowRenderer.allCases)
    func gpuDRM_aWideGamutColorMovesTheWindowToExtendedRangeAndBack(
        drawnBy renderer: WindowRenderer
    ) throws {
        let app = try LaunchedApp(
            test: self, drawnBy: renderer, environment: ["NUCLEUS_FIXTURE_WIDE_GAMUT=1"])
        app.run(until: { frameLines(app.transcript).count >= 150 }) { app.serve() }
        app.terminate()
        app.run(until: { app.exitStatus != nil }) { app.serve() }
        let transcript = app.finish()

        let lines = transcript.split(separator: "\n")
        func values(after marker: String) -> [String] {
            lines.compactMap { line in
                line.range(of: marker).map { String(line[$0.upperBound...]) }
            }
        }
        #expect(
            values(after: "output 1 holds ") == [
                "extended-range content", "standard-range content",
            ],
            "\(transcript)")
        // The window allocates its own buffers, so the half-float format is
        // the window's to choose on every driver: each allocation names its
        // format before " modifier".
        var formats: [String] = []
        for allocation in values(after: "output 1 allocates ") {
            let format = allocation.split(separator: " ").dropFirst().joined(separator: " ")
            guard let end = format.range(of: " modifier") else { continue }
            let name = String(format[..<end.lowerBound])
            if formats.last != name { formats.append(name) }
        }
        #expect(
            formats == ["8-bit sRGB", "half-float extended sRGB", "8-bit sRGB"],
            "\(formats)\n\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// A window on a Display P3 output renders sRGB, which the compositor
    /// converts, until it fills the output. The display may then show its
    /// buffer directly, so it renders to the output's space and declares it,
    /// and returns to sRGB with the window. The compositor reads each buffer
    /// in its own space, so the composition shows the color the window draws
    /// throughout; read as sRGB, the buffer's P3 values would show a different
    /// one.
    @Test(arguments: WindowRenderer.allCases)
    func gpuDRM_aWindowRendersToTheOutputsSpaceWhileItFillsIt(
        drawnBy renderer: WindowRenderer
    ) throws {
        let app = try LaunchedApp(
            test: self, drawnBy: renderer,
            primary: VirtualOutputBackend.Output(
                id: 7, name: "DP-1",
                colorFacts: DisplayColorFacts(primaries: .displayP3, gamma: 2.2),
                pixelWidth: 2880, pixelHeight: 1620, offersDirectLayouts: true))
        func rendered() -> [String] {
            app.transcript.split(separator: "\n").compactMap { line in
                line.range(of: "output 1 renders to ").map { String(line[$0.upperBound...]) }
            }
        }
        func present(_ count: Int) {
            var presentations = 0
            app.run(until: { presentations >= count }) {
                if app.serve() { presentations += 1 }
            }
        }
        app.run(until: { frameLines(app.transcript).last?.scale == 1.5 }) { app.serve() }
        present(60)
        #expect(rendered().isEmpty, "a window the compositor converts converted its own frames")
        try expectBackground(app, "in a window")
        app.fixture.toggleFullscreen(windowTitled: "Linux host fixture")
        app.run(until: { rendered().count == 1 }) { app.serve() }
        present(60)
        try expectBackground(app, "filling the output")
        app.fixture.toggleFullscreen(windowTitled: "Linux host fixture")
        app.run(until: { rendered().count == 2 }) { app.serve() }
        present(60)
        try expectBackground(app, "in a window again")
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()
        #expect(rendered().count == 2 && rendered().last == "sRGB", "\(rendered())")
        // The P3 buffer's own values differ from the color by more than the
        // checks allow.
        #expect(abs(Self.displayP3Gamma22(srgb: Self.background)[0] - 26) > 6)
        try expectCleanExit(app, transcript)
    }

    /// The color the fixture's window draws behind its content.
    private static let background = [0.1, 0.2, 0.3]

    /// The composition shows the window's background as it was drawn.
    private func expectBackground(_ app: LaunchedApp, _ state: String) throws {
        let window = try #require(
            app.fixture.desktop.server.windows.windows.first {
                $0.title == "Linux host fixture"
            })
        let content = window.contentRect(forFrameRect: window.frame)
        let capture = try #require(app.fixture.capture(outputID: 7))
        let column = Int(((content.x + content.width / 2) * 1.5).rounded())
        let row = Int(((content.y + content.height * 3 / 4) * 1.5).rounded())
        let offset = (row * capture.width + column) * 4
        let shown = capture.pixels[offset..<(offset + 3)].reversed().map(Int.init)
        let drawn = Self.background.map { Int(($0 * 255).rounded()) }
        #expect(zip(shown, drawn).allSatisfy { abs($0 - $1) <= 3 }, "\(state): \(shown)")
    }

    /// A window on an HDR10 output learns its display's headroom: its
    /// 1000 cd/m² peak over 203 cd/m² SDR white.
    @Test func gpuDRM_aWindowOnAnHDR10OutputLearnsItsHeadroom() throws {
        let app = try LaunchedApp(
            test: self,
            colorFacts: DisplayColorFacts(
                primaries: .displayP3, supportsPQ: true, supportsBT2020: true,
                desiredMaxLuminance: 1_000, colorspaces: ["Default", "BT2020_RGB"],
                acceptsHDRMetadata: true),
            hdr: true)
        app.run(until: { app.transcript.contains("headroom ") }) { app.serve() }
        app.terminate()
        app.run(until: { app.exitStatus != nil }) {}
        let transcript = app.finish()
        let line = transcript.split(separator: "\n").first { $0.hasPrefix("headroom ") }
        let headroom = line.flatMap { Float($0.split(separator: " ")[1]) }
        #expect(abs((headroom ?? 0) - 1_000 / 203) < 0.01, "\(transcript)")
        try expectCleanExit(app, transcript)
    }

    /// 8-bit Display P3 values, gamma 2.2, of an sRGB color.
    private static func displayP3Gamma22(srgb: [Double]) -> [Int] {
        let linear = srgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        let toP3: [[Double]] = [
            [0.8224621, 0.1775380, 0.0000000],
            [0.0331941, 0.9668058, 0.0000000],
            [0.0170827, 0.0723974, 0.9105199],
        ]
        return toP3.map { row in
            let value = zip(row, linear).map(*).reduce(0, +)
            return Int((pow(value, 1 / 2.2) * 255).rounded())
        }
    }

    /// The compositor's log while `body` runs. The suite runs serially, so
    /// the log is the test's alone while it is redirected.
    private func capturingCompositorLog(_ body: () throws -> Void) throws -> String {
        guard let log = unsafe tmpfile() else {
            Issue.record("no temporary file for the compositor's log")
            return ""
        }
        defer { unsafe fclose(log) }
        unsafe NucleusLogging.redirect(toFileDescriptor: fileno(log))
        defer { NucleusLogging.resetToStandardError() }
        try body()
        NucleusLogging.resetToStandardError()
        var text = ""
        unsafe rewind(log)
        var chunk = [UInt8](repeating: 0, count: 4096)
        while case let count = unsafe fread(&chunk, 1, chunk.count, log), count > 0 {
            text += String(decoding: chunk[..<count], as: UTF8.self)
        }
        return text
    }

    struct Allocation: CustomStringConvertible {
        let size: String
        let format: UInt32
        let modifier: UInt64
        var description: String {
            "\(size) format 0x\(String(format, radix: 16)) modifier 0x\(String(modifier, radix: 16))"
        }
    }

    /// Parse the window's `output N allocates WxH FORMAT modifier 0xM` lines.
    private func allocations(_ transcript: String) -> [Allocation] {
        transcript.split(separator: "\n").compactMap { line in
            guard let start = line.range(of: "allocates ") else { return nil }
            let words = line[start.upperBound...].split(separator: " ")
            guard let modifierIndex = words.firstIndex(of: "modifier"),
                modifierIndex + 1 < words.count,
                let modifier = UInt64(words[modifierIndex + 1].dropFirst(2), radix: 16)
            else { return nil }
            let format: UInt32
            switch words[1..<modifierIndex].joined(separator: " ") {
            case "8-bit sRGB": format = DrmFourcc.argb8888
            case "half-float extended sRGB": format = DrmFourcc.abgr16161616f
            default: return nil
            }
            return Allocation(size: String(words[0]), format: format, modifier: modifier)
        }
    }

    private func expectCleanExit(_ app: LaunchedApp, _ transcript: String) throws {
        #expect(
            transcript.contains("native renderer") == (app.renderer == .native),
            "not drawn by \(app.renderer):\n\(transcript)")
        let status = try #require(
            app.exitStatus, "the application did not exit:\n\(transcript)")
        // WIFEXITED with status 0: the host shut down through its own loop.
        #expect(
            status & 0x7f == 0 && (status >> 8) & 0xff == 0,
            "exit status \(status):\n\(transcript)")
    }

    /// The fixture application connected to a compositor runtime with one
    /// 1920x1080 logical output at 1.5x, so the window renders at a
    /// fractional scale.
    @MainActor
    final class LaunchedApp {
        let fixture: WaylandRouterTestFixture
        let renderer: WindowRenderer
        private let process: SpawnedClient

        var transcript: String { process.transcript }
        var exitStatus: Int32? { process.exitStatus }

        init(
            test: LinuxHostPresentationTests, executable: String = "LinuxHostFixtureApp",
            drawnBy renderer: WindowRenderer = .graphite, environment: [String] = [],
            neighbor: VirtualOutputBackend.Output? = nil,
            primary: VirtualOutputBackend.Output? = nil,
            colorFacts: DisplayColorFacts = .unreported,
            hdr: Bool = false
        ) throws {
            guard let variable = unsafe getenv("NUCLEUS_TEST_DRM_RENDER_NODE"),
                case let node = unsafe String(cString: variable), !node.isEmpty
            else {
                try Test.cancel(
                    "NUCLEUS_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
                )
            }
            fixture = try #require(
                WaylandRouterTestFixture(
                    renderNode: node,
                    outputs: [
                        primary
                            ?? VirtualOutputBackend.Output(
                                id: 7, name: "DP-1", colorFacts: colorFacts, pixelWidth: 2880,
                                pixelHeight: 1620)
                    ] + (neighbor.map { [$0] } ?? []),
                    configuredOutputs: [OutputConfig(name: "DP-1", scale: 1.5, hdr: hdr)]))
            self.renderer = renderer
            process = try SpawnedClient(
                fixture: fixture, path: test.fixturePath(executable),
                environment: environment + ["NUCLEUS_FIXTURE_RENDERER=\(renderer)"])
        }

        /// Serve the outputs in real time for one pass: flip what is due and
        /// compose each output whose repaint deadline has come. Returns
        /// whether an output submitted a frame.
        @discardableResult
        func serve() -> Bool {
            fixture.serveFrames()
        }

        func terminate() {
            process.terminate()
        }

        func finishLoading() throws {
            try #require(process.exitStatus == nil)
            try #require(kill(process.child, SIGUSR1) == 0)
        }

        /// Serve the client and run `pass` until `done` holds, the
        /// application exits, or a minute passes.
        func run(until done: () -> Bool, pollMicroseconds: UInt32 = 2_000, _ pass: () -> Void) {
            let deadline = monotonicNanoseconds() + 60_000_000_000
            while !done(), exitStatus == nil, monotonicNanoseconds() < deadline {
                fixture.dispatchClients()
                pass()
                process.poll()
                if exitStatus == nil { usleep(pollMicroseconds) }
            }
        }

        /// Reap the application, killing it if it has not exited, and
        /// return everything it wrote.
        func finish() -> String {
            process.finish()
        }
    }

    private struct FrameLine {
        var width: Int
        var height: Int
        var scale: Float
        var isOnMainThread: Bool
        var window: String
        var time: UInt64
        var callback: UInt64
        var interval: UInt64
    }

    /// Parse `frame N size WxH scale S thread main|worker window NAME time T callback C interval I`
    /// lines, of every window or only `window`'s.
    private func frameLines(_ transcript: String, window: String? = nil) -> [FrameLine] {
        transcript.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ")
            guard words.count == 16, words[0] == "frame", words[2] == "size",
                words[4] == "scale", words[6] == "thread", words[8] == "window",
                words[10] == "time", window.map({ words[9] == $0 }) ?? true
            else { return nil }
            let extent = words[3].split(separator: "x")
            guard extent.count == 2, let width = Int(extent[0]), let height = Int(extent[1]),
                let scale = Float(words[5]), let time = UInt64(words[11]),
                let callback = UInt64(words[13]), let interval = UInt64(words[15])
            else { return nil }
            return FrameLine(
                width: width, height: height, scale: scale,
                isOnMainThread: words[7] == "main", window: String(words[9]), time: time,
                callback: callback, interval: interval)
        }
    }

    fileprivate func fixturePath(_ name: String) -> String {
        let executable = CommandLine.arguments[0]
        let directory = String(executable[..<executable.lastIndex(of: "/")!])
        let candidates = [
            "\(directory)/\(name)",
            "\(directory)/../\(name)",
        ]
        return candidates.first { unsafe access($0, X_OK) == 0 } ?? candidates[0]
    }

}

#endif
