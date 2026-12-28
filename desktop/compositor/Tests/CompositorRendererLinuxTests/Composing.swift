internal import DmaBufLayout
import FramePlanning
import Glibc
import NucleusGraphics
internal import NucleusRendering
import PaintingVulkan
import RenderModel
import Vulkan
import VulkanC

@testable import CompositorRendererLinux
@testable import Renderer
@testable import RendererVulkan

/// Which renderer composes what a test shows. What a core promises its callers
/// holds with either.
enum Composing: Sendable, Codable, CaseIterable {
    case graphite, native

    var maker: RenderCore<VulkanRenderGPU>.ComposerMaker? {
        switch self {
        case .graphite: nil
        case .native: { VulkanFrameComposer($0, $1) }
        }
    }
}

extension RenderCore where GPU == VulkanRenderGPU {
    /// Show an image of one opaque `gray` that `surface`'s client sent, 16
    /// pixels square, from here on.
    func showClient(_ surface: UInt64, gray: UInt8) throws {
        let side = 16
        let staging = try requireValue(
            makeClientStaging(byteCount: side * side * 4), "the renderer stages no images")
        let mapped = unsafe mmap(
            nil, staging.byteCount, PROT_READ | PROT_WRITE, MAP_SHARED, staging.descriptor, 0)
        try requireTrue(unsafe mapped != MAP_FAILED, "could not map the staging")
        let bytes = unsafe UnsafeMutableRawBufferPointer(start: mapped, count: staging.byteCount)
        for index in 0..<staging.byteCount { unsafe bytes[index] = index % 4 == 3 ? 255 : gray }
        unsafe munmap(mapped, staging.byteCount)
        let upload = try requireValue(
            ClientUpload(
                staging: staging, width: side, height: side, stride: side * 4,
                format: .premultipliedBGRA, rows: nil, lease: nil, receipt: ClientUploadReceipt()),
            "could not describe the upload")
        try requireTrue(
            registerClientUpload(clientSurfaceID: surface, upload: upload)
                && submitPendingClientUploads(for: [surface]), "the renderer refused the upload")
    }
}

/// A layer in the top left corner whose painting Graphite makes, whichever
/// renderer composes. A frame that shows another curve fails with Graphite.
@MainActor
extension RetainedTreeStore {
    private static var curve: UInt64 { 99 }

    /// Add the layer over the root's `count` others.
    func addCurve(over count: Int) throws {
        var transaction = Transaction(contextId: compositorContextId)
        transaction.created = [
            LayerCreated(
                nodeId: Self.curve, kind: .container, position: Point2D(x: 0, y: 0),
                anchorPoint: Point2D(x: 0, y: 0), bounds: Bounds(w: 8, h: 8))
        ]
        transaction.inserted = [
            LayerInserted(nodeId: Self.curve, parentId: 0, index: UInt32(count))
        ]
        try ingest(transaction).get()
    }

    /// Show the curve of `step` there.
    func paintCurve(_ step: Int) throws {
        var payload: [UInt8] = []
        let curve = try requireValue(
            PaintPayload.append(
                to: &payload, verbs: [.move, .cubic], points: [0, 7, 2, 0, 5, 8, 7, Float(step)]),
            "no curve")
        var update = LayerPropertyUpdate(nodeId: Self.curve)
        update.content = .paint(
            resourceHost.paintContents.register(
                [
                    PaintCommand(
                        kind: .path, x: 0, y: 0, w: 8, h: 8, strokeWidth: 1,
                        color: Color(1, 1, 1, 1), payloadOffset: curve.offset,
                        payloadLength: curve.length, stroke: true)
                ], payload: payload, width: 8, height: 8))
        var transaction = Transaction(contextId: compositorContextId)
        transaction.propertyUpdates = [update]
        try ingest(transaction).get()
    }
}

extension ScanoutBuffer {
    var imageHandle: VkBorrowed<VK.Image> { image.borrowed }

    /// The buffer as what `gpu` draws frames into, each over whatever the one
    /// before it left.
    func frameTarget(on gpu: VulkanRenderGPU) -> VulkanFrameTarget {
        VulkanFrameTarget(
            makeSharedImage(), keeping: [self], tiling: VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usageFlags: DmaBufImageUse.renderTarget.usage,
            queueFamily: gpu.device.graphicsQueueFamily, hasAlpha: true, kind: .clientBackingStore)
    }
}
