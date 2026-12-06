// Backend-independent parts of the GPU layer: deferred release, argument tables, format sizes.

import EngineGPU
import Testing

@Suite struct RetirementTests {
    @Test func releasesOnlyAfterTheFrameThatCouldUseIt() {
        let retirement = Retirement()
        retirement.beginFrame(5)
        do {
            _ = GPUBuffer(
                handle: BufferHandle(index: 7, generation: 2),
                info: .init(size: 64, usage: .upload), retirement: retirement)
        }
        #expect(retirement.pendingCount == 1)

        var released: [RetiredResource] = []
        retirement.drain(completed: 4) { released.append($0) }
        #expect(released.isEmpty, "frame 5 may still read it")

        retirement.drain(completed: 5) { released.append($0) }
        #expect(released.count == 1)
        #expect(
            released.first?.kind == .buffer && released.first?.index == 7
                && released.first?.generation == 2)
        #expect(released.first?.frame == 5)
        #expect(retirement.pendingCount == 0)
    }

    @Test func dropBetweenFramesWaitsForTheLastSubmittedFrame() {
        let retirement = Retirement()
        retirement.beginFrame(9)
        // ... frame 9 ends; nothing begun since: the owner dies between frames.
        _ = GPUTexture(
            handle: TextureHandle(index: 0, generation: 0),
            info: TextureInfo(
                dimension: .d2, format: .rgba8Unorm, width: 1, height: 1, depth: 1, mipLevels: 1),
            retirement: retirement)
        var count = 0
        retirement.drain(completed: 8) { _ in count += 1 }
        #expect(count == 0)
        retirement.drain(completed: 9) { _ in count += 1 }
        #expect(count == 1)
    }
}

@Suite struct ArgumentTableTests {
    @Test func tracksOccupiedSlots() {
        let table = ArgumentTable()
            .buffer(BufferHandle(index: 1, generation: 0), offset: 256, at: 3)
            .textureTable(TextureTableHandle(index: 2, generation: 0), at: 17)
            .texture(TextureHandle(index: 4, generation: 1), at: 18)
            .sampler(SamplerHandle(index: 0, generation: 0), at: 1)
        #expect(table.bufferMask == (1 << 3 | 1 << 17))
        #expect(table.textureMask == 1 << 18)
        #expect(table.samplerMask == 1 << 1)
        guard case .buffer(let b, let offset) = table.buffers[3] else {
            Issue.record("slot 3 is not a buffer")
            return
        }
        #expect(b.index == 1 && offset == 256)
        #expect(table.textures[18].generation == 1)
    }

    @Test func isPlainData() {
        // Built per dispatch on the stack: no references, no allocation.
        #expect(_isPOD(ArgumentTable.self))
    }
}

@Suite struct FormatTests {
    // The byte sizes hi_rhi computes (TextureFormat::row_bytes / level_bytes).
    @Test func blockCompressedLevels() {
        #expect(TextureFormat.bc7RgbaUnorm.levelBytes(width: 1024, height: 1024) == 1024 * 1024)
        #expect(TextureFormat.bc4RUnorm.levelBytes(width: 1024, height: 1024) == 512 * 1024)
        #expect(TextureFormat.bc5RgUnorm.rowBytes(width: 6) == 32)
        #expect(TextureFormat.bc7RgbaUnorm.levelBytes(width: 1, height: 1) == 16)
    }

    @Test func uncompressedLevels() {
        #expect(TextureFormat.rgba16Float.levelBytes(width: 3, height: 5) == 3 * 5 * 8)
        #expect(TextureFormat.r8Unorm.rowBytes(width: 7) == 7)
        #expect(TextureDescriptor.fullMipCount(width: 1024, height: 512) == 11)
        #expect(TextureDescriptor.fullMipCount(width: 1, height: 1) == 1)
    }
}
