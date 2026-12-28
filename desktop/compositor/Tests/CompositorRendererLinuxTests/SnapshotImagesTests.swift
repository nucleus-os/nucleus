import SkiaGraphiteBridge
import Testing
import Vulkan
import VulkanC

@testable import FrameExecution
@testable import Renderer

/// The copies kept of what clients showed.
@Suite struct SnapshotImagesTests {
    /// A copy shows its source's pixels for as long as it is named, and takes
    /// memory for as long as the device may read it.
    @Test func gpuHeadless_aCopyIsHeldUntilItIsReleased() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "SnapshotImagesTests"
        ) { _, context, recorder in
            let storage = ImageStorage(limits: .init(deviceBytes: 0))
            let snapshots = SnapshotImages(storage: storage)
            var pixels = [UInt8](repeating: 0, count: 32 * 16 * 4)
            for i in 0..<(32 * 16) {
                pixels[i * 4 + (i % 32 < 16 ? 1 : 2)] = 255
                pixels[i * 4 + 3] = 255
            }
            let source = unsafe recorder.makeTextureImage(
                nucleus.skia.makeRasterImageRGBA(32, 16, pixels.span))
            let name = try requireValue(
                unsafe snapshots.copy(source, range: .standard, recorder: recorder),
                "the copy was refused")
            #expect(storage.bytes(of: .snapshot) == 32 * 16 * 4)

            let read = unsafe recorder.makeOffscreenSurface(32, 16, .standard)
            let image = try unsafe requireValue(snapshots.image(name), "the copy has no image")
            try requireTrue(
                unsafe FramePlanRenderer.present(image, source: nil, onto: read), "not drawn")
            try requireTrue(
                unsafe submitGraphiteAndWait(
                    context: context, recording: recorder.snapRecording(), serial: 1),
                "the submission failed")
            #expect(unsafe context.completedSubmissionTimingCount() == 0)
            storage.settle(submitted: 1)
            #expect(unsafe readGraphiteSurfaceRGBA(context: context, surface: read) == pixels)

            snapshots.release(name)
            let isGone = unsafe snapshots.image(name) == nil
            #expect(isGone)
            #expect(storage.takenBytes == 32 * 16 * 4)
            storage.finished(through: 1)
            #expect(storage.takenBytes == 0)
            snapshots.release(name)
            #expect(snapshots.count == 0)
        }
    }

    @Test func gpuHeadless_noCopyIsMadeWithoutRoom() throws {
        try unsafe withRequiredVulkanGraphite(
            presentation: .headless, applicationName: "SnapshotImagesTests room"
        ) { _, _, recorder in
            let storage = ImageStorage(limits: .init(budget: 1024, ceiling: 1 << 20))
            let snapshots = SnapshotImages(storage: storage)
            let pixels = [UInt8](repeating: 255, count: 32 * 32 * 4)
            let source = unsafe recorder.makeTextureImage(
                nucleus.skia.makeRasterImageRGBA(32, 32, pixels.span))
            #expect(
                unsafe snapshots.copy(source, range: .standard, recorder: recorder) == nil)
            #expect(snapshots.count == 0 && storage.takenBytes == 0)
        }
    }
}
