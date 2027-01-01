import BitmeadowGraphics
import RenderModel
import Testing
import WaylandServer
@testable import CompositorWaylandRuntime

@Test func surfaceDamageProjectsOntoBufferRowsAfterScaleAndTransform() throws {
    let metadata = try #require(
        WaylandShmMetadata(format: 1, width: 16, height: 20, stride: 64))
    let rect = WlRect(x: 1, y: 2, width: 3, height: 2)
    let buffer = WlRect(x: 0, y: -2, width: 10, height: 3)
    let expected = [4..<8, 12..<18, 12..<16, 2..<8, 4..<8, 2..<8, 12..<16, 12..<18]
    for (index, rows) in expected.enumerated() {
        let mapping = SurfaceShmMapping(
            scale: 2, transform: try #require(BufferTransform(rawValue: UInt8(index))),
            source: nil, destination: nil)
        #expect(mapping.rows(metadata, surface: [rect], buffer: [buffer]) == [0..<1, rows])
    }
    let viewport = SurfaceShmMapping(
        scale: 2, transform: .none, source: WlFRect(x: 0, y: 1.25, width: 5, height: 6.5),
        destination: WlSize(width: 6, height: 8))
    #expect(viewport.rows(metadata, surface: [rect], buffer: []) == [5..<9])
    let clipped = WlRect(x: 0, y: 7, width: 2, height: 4)
    #expect(viewport.rows(metadata, surface: [clipped], buffer: []) == [13..<16])
    let outside = WlRect(x: 16, y: 1, width: 2, height: 3)
    #expect(viewport.rows(metadata, surface: [outside], buffer: [outside]).isEmpty)
}

@Test func fragmentedOrUncertainDamageRequiresAFullRefresh() throws {
    let metadata = try #require(
        WaylandShmMetadata(format: 1, width: 16, height: 20, stride: 64))
    var pending: [WlRect] = []
    for y in 0...SurfaceDamage.limit {
        SurfaceDamage.append(WlRect(x: 0, y: Int32(y), width: 2, height: 1), to: &pending)
    }
    let mapping = SurfaceShmMapping(scale: 1, transform: .none, source: nil, destination: nil)
    #expect(mapping.rows(metadata, surface: pending, buffer: []).isEmpty)
    let rect = WlRect(x: 0, y: 2, width: 3, height: 2)
    let merged = SurfaceDamage.merging(
        [rect], Array(repeating: rect, count: SurfaceDamage.limit))
    #expect(mapping.rows(metadata, surface: [], buffer: merged).isEmpty)
    var large = [rect]
    SurfaceDamage.append(WlRect(x: 1, y: 1, width: .max, height: .max), to: &large)
    #expect(mapping.rows(metadata, surface: large, buffer: []).isEmpty)
    let invalid = SurfaceShmMapping(scale: 0, transform: .none, source: nil, destination: nil)
    #expect(invalid.rows(metadata, surface: [rect], buffer: []).isEmpty)
}
