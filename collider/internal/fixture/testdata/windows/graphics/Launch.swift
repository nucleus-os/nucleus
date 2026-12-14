import CRT
import GraphicsLaunch
import NucleusGraphics

@main
struct Launch {
    // Only solid fills cross this fixture boundary. Exercise the same
    // rounded geometry and full-width clipped fill as Toggle and ProgressIndicator.
    private static func panel(_ frame: Int) -> graphics.Panel {
        func box(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ radius: Float, _ rgb: UInt32)
            -> graphics.Box
        {
            let color = Color(
                Float(rgb >> 16) / 255, Float((rgb >> 8) & 255) / 255, Float(rgb & 255) / 255, 1)
            let command = PaintCommand(
                kind: .roundedRect, x: x, y: y, w: w, h: h, radius: radius,
                color: color)
            func byte(_ component: Float) -> UInt32 { UInt32((component * 255).rounded()) }
            let c = command.color
            let argb = byte(c.a) << 24 | byte(c.r) << 16 | byte(c.g) << 8 | byte(c.b)
            return graphics.Box(
                x: command.x, y: command.y, width: command.w, height: command.h,
                radius: command.radius, argb: argb)
        }
        let enabled = frame % 4 >= 2
        let accent: UInt32 = 0x38BDA6
        return graphics.Panel(
            card: box(80, 12, 288, 200, 16, 0x182234),
            selection: box(96, frame.isMultiple(of: 2) ? 60 : 100, 256, 38, 8, 0x2E405A),
            track: box(302, 68, 38, 22, 11, enabled ? accent : 0x53647B),
            thumb: box(enabled ? 321 : 305, 71, 16, 16, 8, 0xFFFFFF),
            rail: box(104, 176, 240, 12, 6, 0x53647B),
            fill: box(104, 176, 240, 12, 6, accent),
            revealed: Float([0, 3, 48, 105, 135, 192, 237, 240][frame]))
    }

    private static func drawPanel() -> Bool {
        let gray = Color(0.5, 0.5, 0.5, 1).components(in: .extendedLinearSRGB)
        guard abs(gray.r - 0.21404114) < 0.000001 else { return false }
        let panels = (0..<8).map(panel)
        return panels.withUnsafeBufferPointer { buffer in
            graphics.drawD3D12(buffer.baseAddress, UInt32(buffer.count))
        }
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
