import Foundation
import GPUCore
import GPUVulkan
import Glibc
import SessionTestSupport
import Testing
import WaylandTestSupport

/// What each commit of a ``DeliveryClient`` carries.
enum DeliveryContent: CustomTestStringConvertible {
    /// A whole image in shared memory, which the compositor uploads.
    case image
    /// Only these rows of it, repainted and damaged.
    case rows(Range<Int>)
    /// A whole image the GPU drew, which the compositor samples in place.
    case gpu

    /// What the phase sweeps compare.
    static let phased: [DeliveryContent] = [.image, .rows(1000..<1064), .gpu]

    var rows: Range<Int>? {
        if case .rows(let rows) = self { rows } else { nil }
    }

    var testDescription: String {
        switch self {
        case .image: "whole image"
        case .rows(let rows): "rows \(rows)"
        case .gpu: "GPU image"
        }
    }
}

/// Two images on the session's GPU for a client to draw by turns, so it
/// never draws into the one on display.
@MainActor
final class GPUDeliveryImages {
    /// DRM_FORMAT_XRGB8888. The images have no transparency, as the shared
    /// memory ones have none, so both compose the same way.
    static let format: UInt32 = 0x3432_5258

    private var device: VulkanDevice
    private var first: GPUTexture
    private var second: GPUTexture
    private let image: TextureDescriptor
    private let width: Int
    private let height: Int

    /// `modifiers` are the layouts the compositor takes ``format`` in.
    init(width: Int, height: Int, modifiers: [UInt64]) throws {
        let path = try #require(
            ProcessInfo.processInfo.environment["BITMEADOW_TEST_DRM_RENDER_NODE"])
        var node = stat()
        try #require(unsafe stat(path, &node) == 0)
        var device = try VulkanDevice(
            renderDevice: UInt64(node.st_rdev), modifiers: modifiers, shaders: [:],
            uniformBuffers: [:], storageBuffers: [])
        let image = TextureDescriptor(
            "delivery", width: width, height: height, format: .bgra8UnormSrgb,
            usage: .renderTarget)
        first = try device.makeTexture(image)
        second = try device.makeTexture(image)
        self.device = device
        self.image = image
        self.width = width
        self.height = height
    }

    /// Replace one image with a new allocation. The client keeps no
    /// reference to the old one, which the compositor may still hold.
    func reallocate(second odd: Bool) throws {
        let texture = try device.makeTexture(image)
        if odd { second = texture } else { first = texture }
    }

    /// Fill one image with an XRGB `color` and wait until the GPU has.
    func draw(second odd: Bool, color: UInt32) {
        func linear(_ shift: UInt32) -> Float {
            let encoded = Float(color >> shift & 255) / 255
            return encoded <= 0.04045 ? encoded / 12.92 : powf((encoded + 0.055) / 1.055, 2.4)
        }
        let pass = RenderPassDescriptor(
            width: width, height: height,
            colors: [
                ColorAttachment(
                    odd ? second.handle : first.handle,
                    load: .clear(SIMD4(linear(16), linear(8), linear(0), 1)))
            ])
        device.frame { frame in frame.render("delivery", pass) { _ in } }
        device.waitIdle()
    }

    /// The image last drawn, as the one plane a client shares.
    func plane(second odd: Bool) throws
        -> (file: OwnedTestFD, offset: UInt32, stride: UInt32, modifier: UInt64)
    {
        func export(_ texture: borrowing GPUTexture) throws
            -> (file: OwnedTestFD, offset: UInt32, stride: UInt32, modifier: UInt64)
        {
            try device.withPresentationImage(texture) { descriptor, modifier, planes, _ in
                try #require(planes.count == 1)
                let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
                try #require(copy >= 0)
                return (OwnedTestFD(copy), planes[0].offset, planes[0].rowPitch, modifier)
            }
        }
        return try odd ? export(second) : export(first)
    }
}
