internal import DmaBufLayout
import Testing
import Vulkan
import VulkanC

@testable import CompositorRendererLinux
@testable import FrameExecution
@testable import RendererVulkan

// Scanout ownership and the DMA-BUF import VkImageCreateInfo chain
// (external-memory + explicit DRM modifier plane layouts), walked via pNext. All
// hardware-independent — the live cross-device import binds in the renderer where
// a matched GBM/Vulkan device exists.
@Suite struct OutputBufferTests {
    @Test func aRejectedReplacementNeverMakesTheFrontWritable() throws {
        let pool = OutputBufferPool(["A", "B"])
        let output = DrmOutputTests.makeOutput()
        output.noteScanoutCommitAccepted(cookie: 1, retaining: try #require(pool.reserve()))
        #expect(output.notePageFlipComplete(cookie: 1, crtc: 0))
        // Cancelling before submission immediately frees B.
        func cancelRecording() throws {
            let recording = try #require(pool.reserve())
            #expect(recording.buffer == "B")
            withExtendedLifetime(recording) { #expect(pool.reserve() == nil) }
        }
        try cancelRecording()
        try cancelRecording()

        // Reject after GPU submission. Neither a free CRTC nor completion
        // of the render alone permits reuse while the copy is outstanding.
        var render = pool.reserve()
        var copy = render
        #expect(render?.buffer == "B")
        withExtendedLifetime(render) { #expect(pool.reserve() == nil) }
        render = nil
        withExtendedLifetime(copy) { #expect(pool.reserve() == nil) }
        copy = nil
        func replace() throws {
            let retry = try #require(pool.reserve())
            #expect(retry.buffer == "B")
            output.noteScanoutCommitAccepted(cookie: 2, retaining: retry)
        }
        try replace()
        #expect(!output.notePageFlipComplete(cookie: 1, crtc: output.crtcId))
        #expect(pool.reserve() == nil)
        #expect(output.notePageFlipComplete(cookie: 2, crtc: 0))
        #expect(pool.reserve()?.buffer == "A")
    }

    @Test func retiringTheBindingDoesNotCancelAGpuWrite() throws {
        final class Image {}
        final class Observer { weak var image: Image? }
        var pool: OutputBufferPool<Image>? = OutputBufferPool([Image(), Image()])
        let output = DrmOutputTests.makeOutput()
        output.noteScanoutCommitAccepted(cookie: 1, retaining: try #require(pool?.reserve()))
        #expect(output.notePageFlipComplete(cookie: 1, crtc: 0))
        var gpu = pool?.reserve()
        let observer = Observer()
        observer.image = gpu?.buffer
        #expect(output.beginRetirement())
        output.noteScanoutDisabled()
        pool = nil
        withExtendedLifetime(gpu) { #expect(observer.image != nil) }
        gpu = nil
        #expect(observer.image == nil)
    }

    @Test func cursorWritesWaitForTheReplacingFlip() throws {
        let output = DrmOutputTests.makeOutput()
        let images = CursorImages([0, 1])
        var writes: [Int] = []
        func upload(_ index: Int) -> Bool {
            writes.append(index)
            return true
        }
        let primary = OutputBufferPool(["primary"])
        func prepare(_ generation: UInt64) -> OutputBufferPool<Int>.Reservation? {
            let image = images.image(of: .init(generation: generation), upload: upload)
            #expect(image != nil)
            return image
        }
        output.noteScanoutCommitAccepted(
            cookie: 1,
            retaining: try #require(primary.reserve()),
            cursor: prepare(1))
        #expect(output.notePageFlipComplete(cookie: 1, crtc: 0))
        output.noteCursorCommitAccepted(cookie: 2, retaining: prepare(2))
        for generation: UInt64 in 3...5 {
            #expect(images.image(of: .init(generation: generation), upload: upload) == nil)
        }
        #expect(writes == [0, 1])
        #expect(output.notePageFlipComplete(cookie: 2, crtc: 0))
        #expect(primary.reserve() == nil)
        #expect(images.image(of: .init(generation: 5)) { _ in false } == nil)
        #expect(images.image(of: .init(generation: 5), upload: upload)?.buffer == 0)
        #expect(images.image(of: .init(generation: 5), upload: upload)?.buffer == 0)
        #expect(writes == [0, 1, 0])

        // A retry clearing the plane must retain the old cursor through
        // the clearing flip even after the plane drops its prepared image.
        final class ClientBuffer {}
        output.noteScanoutCommitAccepted(cookie: 3, retaining: ClientBuffer())
        let spare = try #require(images.image(of: .init(generation: 6), upload: upload))
        withExtendedLifetime(spare) {
            #expect(images.image(of: .init(generation: 7), upload: upload) == nil)
            #expect(!output.notePageFlipComplete(cookie: 2, crtc: 0))
            #expect(output.notePageFlipComplete(cookie: 3, crtc: 0))
            #expect(images.image(of: .init(generation: 7), upload: upload)?.buffer == 1)
        }
    }

    @Test func formats() {
        #expect(vulkanFormatForDrm(DrmFourcc.xrgb8888) == VK_FORMAT_B8G8R8A8_UNORM)
        #expect(vulkanFormatForDrm(DrmFourcc.argb8888) == VK_FORMAT_B8G8R8A8_UNORM)
        #expect(vulkanFormatForDrm(DrmFourcc.xbgr8888) == VK_FORMAT_R8G8B8A8_UNORM)
        #expect(vulkanFormatForDrm(DrmFourcc.abgr8888) == VK_FORMAT_R8G8B8A8_UNORM)
        #expect(
            vulkanFormatForDrm(DrmFourcc.abgr16161616f)
                == VK_FORMAT_R16G16B16A16_SFLOAT)
        #expect(
            vulkanFormatForDrm(DrmFourcc.abgr2101010)
                == VK_FORMAT_A2B10G10R10_UNORM_PACK32)
        #expect(vulkanFormatForDrm(0xffff_ffff) == VK_FORMAT_UNDEFINED)
    }

    @Test func dmaBufImportChain() {
        // DMA-BUF import chain: VkImageCreateInfo → external-memory → modifier.
        let descriptor = DmaBufImageDescriptor(
            fd: -1, width: 256, height: 128, drmFormat: DrmFourcc.xrgb8888,
            modifier: 0x0100_0000_0000_0001,
            planes: [
                DmaBufPlane(offset: 0, rowPitch: 1024),
                DmaBufPlane(offset: 131_072, rowPitch: 512),
            ])

        unsafe withDmaBufImportImageInfo(descriptor) { head in
            let headSType = unsafe head.pointee.sType
            let headFlags = unsafe head.pointee.flags
            let headTiling = unsafe head.pointee.tiling
            let headFormat = unsafe head.pointee.format
            let headWidth = unsafe head.pointee.extent.width
            let headHeight = unsafe head.pointee.extent.height
            let headUsage = unsafe head.pointee.usage
            #expect(headSType == VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, "chain-head-stype")
            #expect(headFlags == 0, "chain-same-fd-not-disjoint")
            #expect(headTiling == VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT, "chain-tiling")
            #expect(headFormat == VK_FORMAT_B8G8R8A8_UNORM, "chain-format")
            #expect(headWidth == 256 && headHeight == 128, "chain-extent")
            #expect(headUsage == VK.ImageUsageFlags.sampledBit.rawValue, "chain-usage")

            guard let raw1 = unsafe head.pointee.pNext else {
                #expect(Bool(false), "chain-link1")
                return
            }
            let external = unsafe raw1.assumingMemoryBound(
                to: VkExternalMemoryImageCreateInfo.self)
            let externalSType = unsafe external.pointee.sType
            let externalHandleTypes = unsafe external.pointee.handleTypes
            #expect(
                externalSType == VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
                "chain-ext-stype")
            #expect(
                externalHandleTypes == VK.ExternalMemoryHandleTypeFlags.dmaBufBitEXT.rawValue,
                "chain-ext-handletype")

            guard let raw2 = unsafe external.pointee.pNext else {
                #expect(Bool(false), "chain-link2")
                return
            }
            let modifier = unsafe raw2.assumingMemoryBound(
                to: VkImageDrmFormatModifierExplicitCreateInfoEXT.self)
            let modifierSType = unsafe modifier.pointee.sType
            let modifierValue = unsafe modifier.pointee.drmFormatModifier
            let planeCount = unsafe modifier.pointee.drmFormatModifierPlaneCount
            #expect(
                modifierSType
                    == VK_STRUCTURE_TYPE_IMAGE_DRM_FORMAT_MODIFIER_EXPLICIT_CREATE_INFO_EXT,
                "chain-mod-stype")
            #expect(modifierValue == 0x0100_0000_0000_0001, "chain-mod-value")
            #expect(planeCount == 2, "chain-mod-plane-count")
            if let layouts = unsafe modifier.pointee.pPlaneLayouts {
                let plane0RowPitch = unsafe layouts[0].rowPitch
                let plane0Offset = unsafe layouts[0].offset
                let plane1RowPitch = unsafe layouts[1].rowPitch
                let plane1Offset = unsafe layouts[1].offset
                #expect(
                    plane0RowPitch == 1024 && plane0Offset == 0,
                    "chain-plane0-layout")
                #expect(
                    plane1RowPitch == 512 && plane1Offset == 131_072,
                    "chain-plane1-layout")
            } else {
                #expect(Bool(false), "chain-plane-layouts")
            }
            let tailIsNil = unsafe modifier.pointee.pNext == nil
            #expect(tailIsNil, "chain-tail-nil")
        }

        let separateFdDescriptor = DmaBufImageDescriptor(
            fd: 10, width: 256, height: 128, drmFormat: DrmFourcc.xrgb8888,
            modifier: 0x0100_0000_0000_0001,
            planes: [
                DmaBufPlane(fd: 10, offset: 0, rowPitch: 1024),
                DmaBufPlane(fd: 11, offset: 131_072, rowPitch: 512),
            ])
        unsafe withDmaBufImportImageInfo(separateFdDescriptor) { head in
            let flags = unsafe head.pointee.flags
            #expect(
                flags == VK.ImageCreateFlags.disjointBit.rawValue,
                "chain-separate-fd-disjoint")
        }
    }
}
