import D3D12Scenes
import GPUD3D12
import ucrt

/// Draws the triangle scene on the GPU it runs on through GPUD3D12 and
/// exits 0 once every pixel matched its geometry, with the triangle's
/// front face in front and then behind.
@main
enum D3D12Fixture {
    static func main() {
        do {
            let outcome = try TriangleScene.run(adapter: .highPerformance)
            print("adapter: \(outcome.adapterName)")
            for (name, mismatches) in [("front", outcome.front), ("back", outcome.back)] {
                print("\(name): \(mismatches.count) mismatched pixels")
                for mismatch in mismatches.prefix(8) { print("  \(mismatch)") }
            }
            exit(outcome.front.isEmpty && outcome.back.isEmpty ? 0 : 1)
        } catch {
            print("failed: \(error)")
            exit(1)
        }
    }
}
