#if os(Linux)
import Glibc
import NucleusCompositorRenderRuntime
import NucleusCompositorServer
import NucleusConfig
import NucleusRenderServerTestSupport
import NucleusRenderer
import NucleusWindowClientContracts
import NucleusWindowClientWayland
import Testing
import WaylandClientDispatch

/// A client that renders at its output's scale is shown one buffer pixel per
/// output pixel, at every scale and wherever its window rests: a window's
/// position in whole logical points must never leave its buffer between
/// output pixels, where the compositor would resample it.
@MainActor
@Suite(.serialized)
struct FractionalScaleAlignmentTests {
    private static let outputID: UInt64 = 7
    private static let tileAction: UInt8 = 6
    private static let black: [UInt8] = [0, 0, 0, 0xFF]
    private static let white: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF]

    private enum Tile: UInt32, CaseIterable {
        case left = 1, right = 2, topLeft = 5, topRight = 6
    }

    @MainActor private final class Latest {
        var size: (width: Int32, height: Int32)?
        var scale: Double?
    }

    /// Records the preferred scale the compositor gives one surface.
    @MainActor private final class ScaleRecorder: WpFractionalScaleV1Events {
        var scale: Double?
        func preferredScale(
            _ proxy: WaylandBorrowedProxy<WpFractionalScaleV1Client>, scale: UInt32
        ) {
            self.scale = Double(scale) / 120
        }
    }

    /// A checkerboard buffer at the output's scale, at its default placement
    /// and at each tile, shows on a 2560×1440 output as an exact checkerboard
    /// of output pixels.
    @Test(arguments: [1, 1.25, 1.5, 1.75, 2])
    func gpuDRM_aBufferAtTheOutputsScaleShowsPixelForPixel(scale: Double) throws {
        let node = try requireRenderNode()
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: node,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: Self.outputID, name: "DP-1", pixelWidth: 2560, pixelHeight: 1440)
                ],
                configuredOutputs: [OutputConfig(name: "DP-1", scale: scale)]))
        let client = try ShmClient(fixture: fixture, title: "checkerboard")
        defer { client.close(fixture: fixture) }
        let latest = Latest()
        client.window.onEvent = { event in
            switch event {
            case .configured(let width, let height, _): latest.size = (width, height)
            case .preferredScale(let value): latest.scale = value
            case .closeRequested: break
            }
        }
        client.pump(fixture, until: { latest.size != nil })
        #expect(latest.scale == scale, "the window's first configure precedes its output's scale")

        // Answer every configure at the size it asks, rendered at the
        // output's scale, and settle.
        var answered: (width: Int32, height: Int32, scale: Double)?
        func answer() throws {
            let size = try #require(latest.size)
            let logical = (
                width: size.width > 0 ? size.width : 401,
                height: size.height > 0 ? size.height : 301
            )
            let bufferScale = latest.scale ?? 1
            if let answered, answered.width == logical.width,
                answered.height == logical.height, answered.scale == bufferScale
            {
                return
            }
            answered = (logical.width, logical.height, bufferScale)
            let width = Int32((Double(logical.width) * bufferScale).rounded())
            let height = Int32((Double(logical.height) * bufferScale).rounded())
            try client.present(
                width: width, height: height, logicalWidth: logical.width,
                logicalHeight: logical.height,
                pixel: { x, y in (x + y) % 2 == 0 ? Self.black : Self.white })
        }
        func settle() throws {
            let end = fixture.nowNs + 1_500_000_000
            while fixture.nowNs < end {
                client.pump(fixture)
                try answer()
                if !fixture.presentFrame() {
                    fixture.run(untilNanoseconds: min(end, fixture.nowNs + 16_000_000))
                }
            }
            client.pump(fixture)
            try answer()
            for _ in 0..<4 {
                client.pump(fixture)
                fixture.presentFrame()
            }
        }
        try settle()
        #expect(latest.scale == scale)
        try expectCheckerboard(fixture, scale: scale, placement: "default placement")

        // A popup and a subsurface are drawn at their window's scale.
        let popup = try client.connection.createPopup(
            parent: client.window,
            configuration: NucleusDesktopPopupConfiguration(
                width: 120, height: 80, anchorX: 10, anchorY: 10, anchorWidth: 1,
                anchorHeight: 1))
        defer { popup.close() }
        let subsurface = try client.connection.createSubsurface(
            parent: client.window,
            configuration: NucleusDesktopSubsurfaceConfiguration(x: 20, y: 20))
        let manager = try #require(client.connection.fractionalScale)
        let popupScale = ScaleRecorder()
        let popupFractional = try manager.getFractionalScale(surface: popup.surface)
        try popupFractional.installListener(popupScale)
        let subsurfaceScale = ScaleRecorder()
        let subsurfaceFractional = try manager.getFractionalScale(surface: subsurface.surface)
        try subsurfaceFractional.installListener(subsurfaceScale)
        defer {
            try? popupFractional.destroy()
            try? subsurfaceFractional.destroy()
        }
        client.pump(fixture, until: { popupScale.scale != nil && subsurfaceScale.scale != nil })
        #expect(popupScale.scale == scale, "a popup's preferred scale")
        #expect(subsurfaceScale.scale == scale, "a subsurface's preferred scale")

        for tile in Tile.allCases {
            fixture.desktop.wayland.executeDeferredAction(
                kind: Self.tileAction, value: tile.rawValue)
            try settle()
            try expectCheckerboard(fixture, scale: scale, placement: "\(tile)")
        }
    }

    /// A shell panel, a layer surface along the output's top edge, renders
    /// at the output's fractional scale and shows pixel for pixel.
    @Test(arguments: [1.25, 1.5, 1.75, 2])
    func gpuDRM_aLayerSurfaceRendersAtTheOutputsScale(scale: Double) throws {
        let node = try requireRenderNode()
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: node,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: Self.outputID, name: "DP-1", pixelWidth: 2560, pixelHeight: 1440)
                ],
                configuredOutputs: [OutputConfig(name: "DP-1", scale: scale)]))
        let client = try ShmClient(fixture: fixture, title: "panel-host")
        defer { client.close(fixture: fixture) }
        let output = try #require(client.connection.outputs.values.first)
        let panel = try #require(
            NucleusDesktopLayerSurface(
                client: client.connection,
                config: NucleusDesktopLayerSurfaceConfiguration(
                    layer: .top, anchor: [.top, .left, .right], width: 0, height: 40,
                    exclusiveZone: 40, namespace: "checkerboard-panel"),
                output: output))
        defer { panel.destroy() }
        let latest = Latest()
        panel.onConfigure = { width, height in latest.size = (Int32(width), Int32(height)) }
        client.pump(fixture, until: { latest.size != nil && panel.scale.preferred != nil })
        #expect(panel.scale.preferred == scale, "the panel's preferred scale")
        let size = try #require(latest.size)
        let width = Int32((Double(size.width) * panel.scale.scale).rounded())
        let height = Int32((Double(size.height) * panel.scale.scale).rounded())
        try client.present(
            on: panel.wlSurface, width: width, height: height,
            showAtLogicalSize: {
                try panel.scale.setLogicalSize(width: size.width, height: size.height)
            },
            pixel: { x, y in (x + y) % 2 == 0 ? Self.black : Self.white })
        let end = fixture.nowNs + 500_000_000
        while fixture.nowNs < end {
            client.pump(fixture)
            if !fixture.presentFrame() {
                fixture.run(untilNanoseconds: min(end, fixture.nowNs + 16_000_000))
            }
        }
        let capture = try #require(fixture.capture(outputID: Self.outputID))
        expectCheckerboard(
            capture, left: 16, top: 8, right: Int(width) - 16, bottom: Int(height) - 8,
            label: "panel at \(scale)")
    }

    /// A window that answers each configure with a checkerboard at the
    /// size asked for, rendered at its preferred scale.
    @MainActor private final class Checkerboard {
        let client: ShmClient
        private let latest = Latest()
        private var answered: (width: Int32, height: Int32, scale: Double)?

        init(_ fixture: WaylandRouterTestFixture, title: String) throws {
            client = try ShmClient(fixture: fixture, title: title)
            client.window.onEvent = { [latest] event in
                switch event {
                case .configured(let width, let height, _): latest.size = (width, height)
                case .preferredScale(let value): latest.scale = value
                case .closeRequested: break
                }
            }
            client.pump(fixture, until: { [latest] in latest.size != nil })
        }

        func answer() throws {
            let size = try #require(latest.size)
            // A zero size leaves the size to the client, which keeps its own.
            let logical = (
                width: size.width > 0 ? size.width : answered?.width ?? 401,
                height: size.height > 0 ? size.height : answered?.height ?? 301
            )
            let scale = latest.scale ?? 1
            if let answered, answered.width == logical.width,
                answered.height == logical.height, answered.scale == scale
            {
                return
            }
            answered = (logical.width, logical.height, scale)
            try client.present(
                width: Int32((Double(logical.width) * scale).rounded()),
                height: Int32((Double(logical.height) * scale).rounded()),
                logicalWidth: logical.width, logicalHeight: logical.height,
                pixel: { x, y in
                    (x + y) % 2 == 0
                        ? FractionalScaleAlignmentTests.black : FractionalScaleAlignmentTests.white
                })
        }
    }

    /// Run until every window has answered its configures and the output
    /// has settled.
    private func settle(_ fixture: WaylandRouterTestFixture, _ windows: [Checkerboard]) throws {
        let end = fixture.nowNs + 1_500_000_000
        while fixture.nowNs < end {
            for window in windows {
                window.client.pump(fixture)
                try window.answer()
            }
            if !fixture.presentFrame() {
                fixture.run(untilNanoseconds: min(end, fixture.nowNs + 16_000_000))
            }
        }
        for _ in 0..<4 {
            for window in windows {
                window.client.pump(fixture)
                try window.answer()
            }
            fixture.presentFrame()
        }
    }

    /// At 1.5 on a 2560×1440 output, whose logical size is 1706⅔×960, a
    /// maximized window covers the output to its last pixel, and two tiles
    /// meet on one output pixel with nothing between them.
    @Test func gpuDRM_windowsCoverAndTileAFractionalOutputWithoutGaps() throws {
        let scale = 1.5
        let node = try requireRenderNode()
        let fixture = try #require(
            WaylandRouterTestFixture(
                renderNode: node,
                outputs: [
                    VirtualOutputBackend.Output(
                        id: Self.outputID, name: "DP-1", pixelWidth: 2560, pixelHeight: 1440)
                ],
                configuredOutputs: [OutputConfig(name: "DP-1", scale: scale)]))
        let first = try Checkerboard(fixture, title: "first")
        defer { first.client.close(fixture: fixture) }
        try settle(fixture, [first])
        fixture.desktop.wayland.executeDeferredAction(
            kind: Self.tileAction, value: Tile.left.rawValue)
        try settle(fixture, [first])
        let second = try Checkerboard(fixture, title: "second")
        defer { second.client.close(fixture: fixture) }
        try settle(fixture, [first, second])
        fixture.desktop.wayland.executeDeferredAction(
            kind: Self.tileAction, value: Tile.right.rawValue)
        try settle(fixture, [first, second])
        let left = try content(of: "first", fixture)
        let right = try content(of: "second", fixture)
        #expect(
            left.x + Double(left.width) == right.x,
            "the tiles meet at one point: \(left) and \(right)")
        #expect(
            right.x + Double(right.width) >= 2560 / scale,
            "the right tile reaches the output's edge: \(right)")
        let seam = Int((right.x * scale).rounded())
        let tiled = try #require(fixture.capture(outputID: Self.outputID))
        let top = Int((max(left.y, right.y) * scale).rounded(.up)) + 16
        // Across the seam the checkerboard alternates without a break: the
        // left tile's last pixel, under its hairline border, and the right
        // tile's first. A gap would show something else between them.
        var gaps: [Int] = []
        for y in stride(from: top, to: 1440 - 16, by: 37) {
            let tones = ((seam - 4)...(seam + 3)).map { tone(tiled, x: $0, y: y) }
            let alternates = zip(tones, tones.dropFirst()).allSatisfy { pair in
                guard let a = pair.0, let b = pair.1 else { return false }
                return a != b
            }
            if !alternates { gaps.append(y) }
        }
        #expect(
            gaps.isEmpty,
            "rows with something between the tiles at pixel \(seam): \(gaps.prefix(8)); row \(gaps.first ?? 0): \(((seam - 4)...(seam + 3)).map { pixel(tiled, x: $0, y: gaps.first ?? 0) })"
        )

        // The focused window, maximized, reaches the output's last column;
        // its rounded corners are left out.
        fixture.desktop.wayland.executeDeferredAction(kind: Self.tileAction, value: 9)
        try settle(fixture, [first, second])
        let maximized = try content(of: "second", fixture)
        #expect(
            maximized.width == 1707,
            "a maximized window is the output's width rounded up: \(maximized)")
        let capture = try #require(fixture.capture(outputID: Self.outputID))
        expectCheckerboard(
            capture, left: 16, top: Int((Double(maximized.y) * scale).rounded(.up)) + 16,
            right: 2560, bottom: 1440 - 16, label: "maximized, content \(maximized)")
    }

    private func content(
        of title: String, _ fixture: WaylandRouterTestFixture
    ) throws -> WindowRect {
        let window = try #require(
            fixture.desktop.server.windows.windows.first { $0.title == title })
        return window.contentRect(forFrameRect: window.frame)
    }

    /// The window's content, inset from its edges and rounded corners, holds
    /// only black and white output pixels, alternating in both directions.
    private func expectCheckerboard(
        _ fixture: WaylandRouterTestFixture, scale: Double, placement: String
    ) throws {
        let window = try #require(
            fixture.desktop.server.windows.windows.first { $0.title == "checkerboard" })
        let content = window.contentRect(forFrameRect: window.frame)
        let capture = try #require(fixture.capture(outputID: Self.outputID))
        let inset = 16
        let x = Double(content.x)
        let y = Double(content.y)
        expectCheckerboard(
            capture,
            left: Int((x * scale).rounded(.up)) + inset,
            top: Int((y * scale).rounded(.up)) + inset,
            right: Int(((x + Double(content.width)) * scale).rounded(.down)) - inset,
            bottom: Int(((y + Double(content.height)) * scale).rounded(.down)) - inset,
            label: "\(placement) at \(scale), content \(content)")
    }

    /// The output pixels from `left` to `right` and `top` to `bottom` are
    /// only black and white, alternating in both directions.
    private func expectCheckerboard(
        _ capture: RenderCorePixelCapture, left: Int, top: Int, right: Int, bottom: Int,
        label: String
    ) {
        #expect(right > left + 8 && bottom > top + 8, "\(label): region too small")
        guard right > left + 8, bottom > top + 8 else { return }
        var blended = 0
        var broken = 0
        var firstFault: String?
        for y in stride(from: top, to: bottom, by: 7) {
            for x in left..<right {
                guard let value = level(capture, x: x, y: y) else {
                    blended += 1
                    if firstFault == nil {
                        firstFault = "(\(x), \(y)) is \(pixel(capture, x: x, y: y))"
                    }
                    continue
                }
                if x > left, let previous = level(capture, x: x - 1, y: y), previous == value {
                    broken += 1
                    if firstFault == nil { firstFault = "(\(x), \(y)) repeats its neighbour" }
                }
            }
        }
        #expect(
            blended == 0 && broken == 0,
            "\(label): \(blended) blended and \(broken) repeated pixels; first at \(firstFault ?? "-")"
        )
    }

    /// Whether the pixel is black (false) or white (true); nil when it is
    /// neither, a blend of the two.
    private func level(_ capture: RenderCorePixelCapture, x: Int, y: Int) -> Bool? {
        let value = pixel(capture, x: x, y: y)
        guard value.count == 4 else { return nil }
        let channels = value[0..<3]
        if channels.allSatisfy({ $0 <= 8 }) { return false }
        if channels.allSatisfy({ $0 >= 247 }) { return true }
        return nil
    }

    /// Like `level`, but a white the window's translucent hairline border
    /// darkens still counts as white.
    private func tone(_ capture: RenderCorePixelCapture, x: Int, y: Int) -> Bool? {
        let value = pixel(capture, x: x, y: y)
        guard value.count == 4, value[0] == value[1], value[1] == value[2] else { return nil }
        if value[0] <= 8 { return false }
        if value[0] >= 160 { return true }
        return nil
    }

    private func pixel(_ capture: RenderCorePixelCapture, x: Int, y: Int) -> [UInt8] {
        guard x >= 0, y >= 0, x < capture.width, y < capture.height else { return [] }
        let offset = (y * capture.width + x) * 4
        return Array(capture.pixels[offset..<(offset + 4)])
    }

    private func requireRenderNode() throws -> String {
        guard let variable = unsafe getenv("NUCLEUS_TEST_DRM_RENDER_NODE"),
            case let node = unsafe String(cString: variable), !node.isEmpty
        else {
            try Test.cancel(
                "NUCLEUS_TEST_DRM_RENDER_NODE is not provisioned; the DRM lane runs only under Collider on a machine with a render node"
            )
        }
        return node
    }
}
#endif
