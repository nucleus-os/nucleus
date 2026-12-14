import CRT
import GraphicsLaunch
import NucleusGraphics
import NucleusSkiaGraphiteBridge

@main
struct Launch {
    private final class Replay {
        let widths: [Float] = [0, 3, 48, 105, 135, 192, 237, 240]
        var calls = 0
    }

    private static func drawPanel() -> Bool {
        let gray = Color(0.5, 0.5, 0.5, 1).components(in: .extendedLinearSRGB)
        guard abs(gray.r - 0.21404114) < 0.000001 else { return false }
        weak var witness: Replay?
        do {
            let replay = Replay()
            witness = replay
            guard drawPanel(replay), replay.calls == 2 * replay.widths.count else { return false }
        }
        guard witness == nil else { return false }
        print("Swift paint replay completed 16 callbacks and released its capture")
        return true
    }

    private static func drawPanel(_ replay: Replay) -> Bool {
        return graphics.drawD3D12(
            .init { canvas, index in
                let frame = Int(index)
                guard frame == replay.calls % replay.widths.count, canvas.isValid() else {
                    return false
                }
                replay.calls += 1
                let enabled = frame % 4 >= 2
                let accent: UInt32 = 0x38BDA6
                func box(
                    _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ radius: Float, _ rgb: UInt32
                )
                    -> PaintCommand
                {
                    let color = Color(
                        Float(rgb >> 16) / 255, Float((rgb >> 8) & 255) / 255,
                        Float(rgb & 255) / 255, 1)
                    return PaintCommand(
                        kind: .roundedRect, x: x, y: y, w: w, h: h, radius: radius, color: color)
                }

                // Reveal a full-size fill through a scoped path clip, as in ProgressIndicator.
                let right = 104 + replay.widths[frame]
                var payload: [UInt8] = []
                guard
                    let clip = PaintPayload.append(
                        to: &payload, verbs: [.move, .line, .line, .line, .close],
                        points: [104, 176, right, 176, right, 188, 104, 188])
                else { return false }
                let commands: [PaintCommand] = [
                    box(80, 12, 288, 200, 16, 0x182234),
                    box(96, frame.isMultiple(of: 2) ? 60 : 100, 256, 38, 8, 0x2E405A),
                    box(302, 68, 38, 22, 11, enabled ? accent : 0x53647B),
                    box(enabled ? 321 : 305, 71, 16, 16, 8, 0xFFFFFF),
                    box(104, 176, 240, 12, 6, 0x53647B),
                    PaintCommand(kind: .save),
                    PaintCommand(
                        kind: .clipPath, payloadOffset: clip.offset, payloadLength: clip.length,
                        antialias: false),
                    box(104, 176, 240, 12, 6, accent),
                    PaintCommand(kind: .restore),
                ]
                PaintRasterizer.draw(
                    commands: commands, payload: payload, onto: canvas, scaleX: 1, scaleY: 1,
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
