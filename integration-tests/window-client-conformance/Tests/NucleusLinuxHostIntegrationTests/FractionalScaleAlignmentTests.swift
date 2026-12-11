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
        let left = Int((x * scale).rounded(.up)) + inset
        let top = Int((y * scale).rounded(.up)) + inset
        let right = Int(((x + Double(content.width)) * scale).rounded(.down)) - inset
        let bottom = Int(((y + Double(content.height)) * scale).rounded(.down)) - inset
        #expect(right > left + 8 && bottom > top + 8, "\(placement): content \(content)")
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
            "\(placement) at \(scale): \(blended) blended and \(broken) repeated pixels in the content at \(content); first at \(firstFault ?? "-")"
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
