package struct DmaBufPlane: Equatable, Sendable {
    /// Borrowed or owned dmabuf fd for this plane. `-1` means use the
    /// descriptor's primary fd. `importDmaBufImage` consumes the fds it receives.
    package let fd: Int32
    package let offset: UInt64
    package let rowPitch: UInt64
    package init(fd: Int32 = -1, offset: UInt64, rowPitch: UInt64) {
        self.fd = fd
        self.offset = offset
        self.rowPitch = rowPitch
    }
}

package struct DmaBufImageDescriptor: Sendable {
    package let fd: Int32
    package let width: UInt32
    package let height: UInt32
    /// DRM fourcc (e.g. `DRM_FORMAT_XRGB8888`).
    package let drmFormat: UInt32
    package let modifier: UInt64
    package let planes: [DmaBufPlane]
    package let use: DmaBufImageUse

    /// Validate the shared limits before duplicating descriptors or narrowing
    /// dimensions for drawing. Only a linear modifier defines a byte interval
    /// from row pitch alone. Device support and allocation size are checked
    /// by the importer, and protocol-specific limits by the client adapter.
    /// A modifier can add planes of its own to the format's.
    package var hasValidLayout: Bool {
        let formats = DrmFourcc.planes(drmFormat)
        guard width > 0, height > 0, Int32(exactly: width) != nil, Int32(exactly: height) != nil,
            !formats.isEmpty, (formats.count...3).contains(planes.count),
            planes.allSatisfy({ ($0.fd >= 0 || fd >= 0) && $0.rowPitch > 0 })
        else { return false }
        guard modifier == 0 else { return true }
        return zip(planes, formats).allSatisfy { plane, format in
            let row = format.rowBytes(width: width)
            let (span, overflow) = plane.rowPitch.multipliedReportingOverflow(
                by: format.rows(height: height) - 1)
            return plane.rowPitch >= row && !overflow && span <= UInt64.max - row
                && plane.offset <= UInt64.max - row - span
        }
    }

    package init(
        fd: Int32, width: UInt32, height: UInt32, drmFormat: UInt32, modifier: UInt64,
        planes: [DmaBufPlane], use: DmaBufImageUse = .sampled
    ) {
        self.fd = fd
        self.width = width
        self.height = height
        self.drmFormat = drmFormat
        self.modifier = modifier
        self.planes = planes
        self.use = use
    }
}

/// What the renderer does with an imported DMA-BUF. The use fixes both the
/// usage the image is created with and the format features its modifier must
/// offer, so the modifier table a use advertises and the import it performs
/// agree.
package enum DmaBufImageUse: Sendable, CaseIterable {
    /// Client content the compositor samples.
    case sampled
    /// A buffer the renderer draws into and reads back: an output's scanout
    /// slot or a capture target. Frames draw into it as a color attachment and
    /// copy out of it. Graphite also needs an input attachment, and draws into
    /// one only where a test has it play a client.
    case renderTarget
    /// A buffer another device scans out that the renderer copies each frame
    /// into, because it cannot render in the layout that device takes:
    /// NVIDIA offers linear only as a copy destination.
    case copyDestination
    /// A client buffer the renderer copies into memory a GPU that does not
    /// sample its layout reads.
    case copySource
}

package struct DmaBufFormatModifier: Hashable, Sendable {
    package let format: UInt32
    package let modifier: UInt64

    package init(format: UInt32, modifier: UInt64) {
        self.format = format
        self.modifier = modifier
    }
}
