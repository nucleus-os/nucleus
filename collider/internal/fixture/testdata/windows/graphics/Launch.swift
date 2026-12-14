import CRT
import GraphicsLaunch
import NucleusGraphics
import NucleusLayers
import NucleusSkiaGraphiteBridge
import NucleusTextBackend
import NucleusUI

private struct Frame {
    let commands: [PaintCommand]
    let payload: [UInt8]
}

@MainActor
private final class Panels: PaintContentRegistrar {
    private(set) var frames: [Frame] = []
    // Keep the text leases alive through the final GPU retirement.
    private var registrations: [RegisteredPaint] = []

    func register(
        resourceHostHandle: UInt64, width: Float, height: Float,
        commands: Span<PaintCommand>, payload: Span<UInt8>
    ) throws(PaintContentRegistrationError) -> UInt64 {
        guard width == 384, height == 224 else { throw .invalidArgument }
        frames.append(
            Frame(
                commands: (0..<commands.count).map { commands[$0] },
                payload: (0..<payload.count).map { payload[$0] }))
        return UInt64(frames.count)
    }

    func record() -> Bool {
        let services = UIHostServices.inMemory()
        let text = services.textSystem
        guard SkiaTextLayoutBackend.install(in: text) else { return false }
        let base = LayerRuntimeHost.inMemory()
        let ops = base.operations
        let runtime = LayerRuntimeHost(
            operations: Host(
                imageRegistrar: ops.imageRegistrar,
                paintContentRegistrar: self, runtimeEffectRegistrar: ops.runtimeEffectRegistrar,
                clientSurfaceBinder: ops.clientSurfaceBinder,
                contextIDAllocator: ops.contextIDAllocator,
                implicitActionRegistrar: ops.implicitActionRegistrar), lifecycle: base.lifecycle)
        guard
            let layers = try? NucleusLayers.Context(
                commitSink: InMemoryCommitSink(runtimeHost: runtime))
        else { return false }
        let ui = UIContext(services: services, runtimeHost: runtime)
        return ui.construct {
            let labels = [
                ("Transfers", 104.0, 44.0), ("Automatic sync", 108, 85), ("Downloads", 108, 125),
            ].map { value, x, y in
                let label = Label(value)
                label.font = Font(
                    descriptor: FontDescriptor(familyName: "Panel Roboto", pointSize: 16))
                label.textColor = Color(1, 1, 1, 1)
                label.placeBaseline(at: y, x: x, width: 180)
                return label
            }
            for (index, width) in [0.0, 3, 48, 105, 135, 192, 237, 240].enumerated() {
                let context = GraphicsContext(textSystem: text)
                let enabled = index % 4 >= 2
                let accent: UInt32 = 0x38BDA6
                @MainActor func box(
                    _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double,
                    _ rgb: UInt32
                ) {
                    let color = Color(
                        Float(rgb >> 16) / 255, Float((rgb >> 8) & 255) / 255,
                        Float(rgb & 255) / 255, 1)
                    context.fillRect(
                        Rect(x: x, y: y, width: w, height: h), color: color, cornerRadius: radius)
                }
                box(80, 12, 288, 200, 16, 0x182234)
                box(96, index.isMultiple(of: 2) ? 60 : 100, 256, 38, 8, 0x2E405A)
                box(302, 68, 38, 22, 11, enabled ? accent : 0x53647B)
                box(enabled ? 321 : 305, 71, 16, 16, 8, 0xFFFFFF)
                box(104, 176, 240, 12, 6, 0x53647B)
                context.withGraphicsState {
                    context.shouldAntialias = false
                    context.clip(to: Rect(x: 104, y: 176, width: width, height: 12))
                    context.shouldAntialias = true
                    box(104, 176, 240, 12, 6, accent)
                }
                for label in labels {
                    context.withGraphicsState {
                        context.translateBy(x: label.frame.origin.x, y: label.frame.origin.y)
                        label.draw(in: context)
                    }
                }
                guard
                    let registration = try? PaintRegistration.register(
                        context.recording, width: 384, height: 224, in: layers, textSystem: text)
                else { return false }
                registrations.append(registration)
            }
            return frames.count == 8
        }
    }
}

@main
struct Launch {
    private final class Replay {
        let frames: [Frame]
        var calls = 0
        init(_ frames: [Frame]) { self.frames = frames }
    }

    @MainActor
    private static func drawPanel() -> Bool {
        let gray = Color(0.5, 0.5, 0.5, 1).components(in: .extendedLinearSRGB)
        guard abs(gray.r - 0.21404114) < 0.000001, graphics.prepareText() else { return false }
        weak var witness: Replay?
        var handles: [UInt64] = []
        do {
            let panels = Panels()
            guard panels.record() else { return false }
            let replay = Replay(panels.frames)
            witness = replay
            handles = panels.frames.flatMap {
                $0.commands.filter { $0.kind == .textLayout }.map(\.textLayoutHandle)
            }
            guard handles.count == 24, handles.allSatisfy({ graphics.hasLayout($0) }),
                withExtendedLifetime(panels, { drawPanel(replay) }), replay.calls == 16
            else { return false }
        }
        guard witness == nil else { return false }
        for handle in handles {
            guard !graphics.hasLayout(handle) else { return false }
        }
        print("Swift paint replay completed 16 callbacks and released its capture and text layouts")
        return true
    }

    private static func drawPanel(_ replay: Replay) -> Bool {
        return graphics.drawD3D12(
            .init { canvas, index in
                guard Int(index) == replay.calls % replay.frames.count, canvas.isValid() else {
                    return false
                }
                replay.calls += 1
                let frame = replay.frames[Int(index)]
                PaintRasterizer.draw(
                    commands: frame.commands, payload: frame.payload,
                    onto: canvas, scaleX: 1, scaleY: 1,
                    resolveImage: { _ in nil }, resolveEffect: { _ in nil })
                return true
            })
    }

    // These are fixture arguments. No public selection API is implied.
    static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        let request = arguments.first ?? "auto"
        let preferred = arguments.dropFirst().first ?? "d3d12"
        let candidates =
            request == "auto" ? [preferred, preferred == "vulkan" ? "d3d12" : "vulkan"] : [request]
        for candidate in candidates {
            let ok: Bool
            switch candidate {
            case "vulkan":
                guard graphics.hasVulkan() else {
                    print("Vulkan was not packaged")
                    continue
                }
                ok = graphics.drawVulkan()
            case "d3d12":
                guard graphics.hasCompiler() else {
                    print("D3D12 requires the packaged DXC libraries")
                    continue
                }
                ok = drawPanel()
            default:
                print("Unknown graphics request", candidate)
                exit(2)
            }
            // A failure after committing a device is terminal.
            guard ok else { exit(1) }
            print(candidate == "vulkan" ? "Graphite Vulkan complete" : "Graphite D3D12 complete")
            return
        }
        print("Unavailable graphics request")
        exit(2)
    }
}
