// Writeback: a CRTC's writeback connector writes the frame the CRTC composes
// into a framebuffer, the pixels the display controller scans out rather than
// the renderer's own target. A capture reads the frame a display actually
// showed, cursor plane and all.
//
// The kernel routes a writeback connector to a CRTC only in a modeset, so an
// output binds its CRTC's writeback connector whenever it commits its full
// state, and a capture adds just a framebuffer and an out-fence to an ordinary
// flip. The fence signals once the controller has written the frame.
//
// LIFETIME: a capture's buffer retains the display device's GBM device; its
// framebuffer retains the buffer and the DRM device. The out-fence descriptor
// is closed with the capture.

import Glibc
import NucleusCompositorDrmC
import NucleusDrm

/// A CRTC's writeback connector and the property ids a commit sets on it.
struct WritebackConnector: Sendable, Equatable {
    let connectorId: UInt32
    let crtcIdProperty: UInt32
    let framebufferProperty: UInt32
    let outFenceProperty: UInt32

    /// The writeback format every capture uses.
    static let format = drmFormatXRGB8888

    /// The writeback connector that can take `crtcId`'s frames in
    /// XRGB8888, or nil when the device has none: writeback connectors are
    /// listed only once the client enabled them.
    static func find(fd: Int32, crtcId: UInt32) -> WritebackConnector? {
        guard let resources = DrmResources(fd: fd),
            let crtcIndex = resources.crtcIds.firstIndex(of: crtcId), crtcIndex < 32
        else { return nil }
        let crtcBit = UInt32(1) << UInt32(crtcIndex)
        for connectorId in resources.connectorIds {
            guard let connector = DrmConnector(fd: fd, connectorId: connectorId),
                connector.connectorType == UInt32(DRM_MODE_CONNECTOR_WRITEBACK),
                connector.encoderIds.contains(where: { encoderId in
                    guard let encoder = DrmEncoder(fd: fd, encoderId: encoderId) else {
                        return false
                    }
                    return encoder.possibleCrtcs & crtcBit != 0
                })
            else { continue }
            let properties = DrmProperties.enumerate(
                fd: fd, objectId: connectorId, kind: .connector)
            let crtcProperty = DrmProperties.findId(in: properties, name: "CRTC_ID")
            let framebuffer = DrmProperties.findId(in: properties, name: "WRITEBACK_FB_ID")
            let outFence = DrmProperties.findId(in: properties, name: "WRITEBACK_OUT_FENCE_PTR")
            guard crtcProperty != 0, framebuffer != 0, outFence != 0,
                let formatsBlob = DrmProperties.findValue(
                    in: properties, name: "WRITEBACK_PIXEL_FORMATS"),
                let blob = DrmPropertyBlob(fd: fd, blobId: UInt32(truncatingIfNeeded: formatsBlob)),
                writebackFormats(blob.bytes).contains(format)
            else { continue }
            return WritebackConnector(
                connectorId: connectorId, crtcIdProperty: crtcProperty,
                framebufferProperty: framebuffer, outFenceProperty: outFence)
        }
        return nil
    }

    /// The fourcc codes a WRITEBACK_PIXEL_FORMATS blob lists.
    static func writebackFormats(_ bytes: [UInt8]) -> [UInt32] {
        stride(from: 0, to: bytes.count - bytes.count % 4, by: 4).map {
            UInt32(bytes[$0]) | UInt32(bytes[$0 + 1]) << 8 | UInt32(bytes[$0 + 2]) << 16
                | UInt32(bytes[$0 + 3]) << 24
        }
    }
}

/// One frame a display controller wrote back: XRGB8888 rows, `stride` bytes
/// apart, the X byte undefined.
package struct WritebackFrame: Sendable, Equatable {
    package let width: UInt32
    package let height: UInt32
    package let stride: UInt32
    package let pixels: [UInt8]

    /// The pixel at (`x`, `y`) as 0xRRGGBB.
    package func rgb(x: UInt32, y: UInt32) -> UInt32 {
        let offset = Int(y) * Int(stride) + Int(x) * 4
        return UInt32(pixels[offset]) | UInt32(pixels[offset + 1]) << 8
            | UInt32(pixels[offset + 2]) << 16
    }
}

/// A capture of one output's next frame: the buffer the controller writes,
/// the out-fence the commit returns, and who waits for the frame.
@MainActor
@safe final class WritebackCapture {
    let framebuffer: DrmFramebuffer
    private let buffer: GbmBuffer
    let width: UInt32
    let height: UInt32
    /// Where the commit writes the out-fence descriptor.
    let outFence: UnsafeMutablePointer<Int32>
    private var completion: (@MainActor (WritebackFrame?) -> Void)?

    private init(
        framebuffer: DrmFramebuffer, buffer: GbmBuffer, width: UInt32, height: UInt32,
        completion: @escaping @MainActor (WritebackFrame?) -> Void
    ) {
        self.framebuffer = framebuffer
        self.buffer = buffer
        self.width = width
        self.height = height
        unsafe self.outFence = .allocate(capacity: 1)
        unsafe outFence.initialize(to: -1)
        self.completion = completion
    }

    /// A linear XRGB8888 buffer on the display device sized to the output,
    /// with a framebuffer over it, or nil when either cannot be made.
    static func make(
        gbm: GbmDeviceLifetime, device: DrmDeviceLifetime, width: UInt32, height: UInt32,
        completion: @escaping @MainActor (WritebackFrame?) -> Void
    ) -> WritebackCapture? {
        guard
            let created = unsafe gbm_bo_create(
                gbm.handle, width, height, WritebackConnector.format,
                GBM_BO_USE_LINEAR.rawValue | GBM_BO_USE_RENDERING.rawValue)
        else { return nil }
        let buffer = unsafe GbmBuffer(adopting: created, device: gbm)
        guard
            let framebuffer = unsafe DrmFramebuffer(
                device: device, handleOwner: buffer, width: width, height: height,
                pixelFormat: WritebackConnector.format,
                handles: [gbm_bo_get_handle(buffer.handle).u32],
                pitches: [gbm_bo_get_stride(buffer.handle)], offsets: [0],
                modifiers: [drmFormatModLinear])
        else { return nil }
        return WritebackCapture(
            framebuffer: framebuffer, buffer: buffer, width: width, height: height,
            completion: completion)
    }

    isolated deinit {
        complete(nil)
        if unsafe outFence.pointee >= 0 { close(unsafe outFence.pointee) }
        unsafe outFence.deinitialize(count: 1)
        unsafe outFence.deallocate()
    }

    /// Once the commit that carried the capture flipped: whether the
    /// controller finished writing, reading the frame when it did. Never
    /// waits; a controller that composes on the CPU, as vkms does, finishes
    /// well after the flip. A commit that returned no fence ends the capture.
    func finishIfWritten() -> Bool {
        let fence = unsafe outFence.pointee
        guard fence >= 0 else {
            complete(nil)
            return true
        }
        var poll = pollfd(fd: fence, events: Int16(POLLIN), revents: 0)
        guard unsafe Glibc.poll(&poll, 1, 0) == 1 else { return false }
        complete(read())
        return true
    }

    /// End the capture without a frame: its commit failed or its output went away.
    func abandon() { complete(nil) }

    private func complete(_ frame: WritebackFrame?) {
        guard let completion else { return }
        self.completion = nil
        completion(frame)
    }

    private func read() -> WritebackFrame? {
        var stride: UInt32 = 0
        var mapping: UnsafeMutableRawPointer?
        guard
            let mapped = unsafe gbm_bo_map(
                buffer.handle, 0, 0, width, height, GBM_BO_TRANSFER_READ.rawValue, &stride,
                &mapping)
        else { return nil }
        defer { unsafe gbm_bo_unmap(buffer.handle, mapping) }
        let pixels = unsafe Array(
            UnsafeRawBufferPointer(start: mapped, count: Int(stride) * Int(height)))
        return WritebackFrame(width: width, height: height, stride: stride, pixels: pixels)
    }
}
