import D3D12Scenes
import GPUD3D12
import Testing

/// GPUD3D12 on WARP, the software rasterizer every Windows installation
/// carries, so the check runs where no GPU is.
@Suite struct TriangleTests {
    /// A back-culling pipeline draws the counter-clockwise triangle with
    /// counter-clockwise faces in front and culls it with clockwise ones,
    /// and each pixel matches the geometry.
    @Test func trianglePixelsMatchTheirGeometry() throws {
        let outcome = try TriangleScene.run(adapter: .software)
        #expect(outcome.front.isEmpty, "front: \(outcome.front.prefix(8))")
        #expect(outcome.back.isEmpty, "back: \(outcome.back.prefix(8))")
    }
}
