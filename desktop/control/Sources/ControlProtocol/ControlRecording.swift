package import BitmeadowPresentation

/// A `record` request: copy every frame an output shows into a ring of
/// shared-memory slots until the client closes its connection.
package struct ControlRecordRequest: Codable, Equatable, Sendable {
    package var output: OutputID
    /// The recording's width in pixels; its height keeps the output's aspect.
    /// Zero records at the output's own size.
    package var width: UInt32
    /// How many frames the reader may hold at once. A frame that finds no
    /// free slot is not recorded, and the next recorded frame's number shows
    /// the gap.
    package var slots: UInt32

    package static let defaultWidth: UInt32 = 960
    package static let defaultSlots: UInt32 = 8
    package static let maximumSlots: UInt32 = 64

    package init(
        output: OutputID, width: UInt32 = Self.defaultWidth, slots: UInt32 = Self.defaultSlots
    ) {
        self.output = output
        self.width = width
        self.slots = slots
    }
}

/// A recording that started. Its ring travels beside the response as one
/// memfd: a header page of one state word per slot, then the slots, each
/// `stride * height` bytes of ARGB8888 rows rounded up to a page.
package struct ControlRecording: Codable, Equatable, Sendable {
    package var output: OutputID
    package var width: UInt32
    package var height: UInt32
    package var stride: UInt32
    /// The pixels' DRM fourcc: each pixel is blue, green, red, then alpha.
    package var format: String
    package var slots: UInt32

    package static let headerBytes = 4096

    package init(
        output: OutputID, width: UInt32, height: UInt32, stride: UInt32, slots: UInt32,
        format: String = "ARGB8888"
    ) {
        self.output = output
        self.width = width
        self.height = height
        self.stride = stride
        self.format = format
        self.slots = slots
    }

    /// Validate the entire layout before either peer sizes or maps the file.
    package var layout: (slotBytes: Int, ringBytes: Int)? {
        guard slots > 0, slots <= ControlRecordRequest.maximumSlots,
            format == "ARGB8888", width > 0, height > 0, width <= stride / 4
        else { return nil }
        let page = Self.headerBytes
        let maxPages = (Int.max - page) / Int(slots) / page
        guard Int(height) <= maxPages * page / Int(stride) else { return nil }
        let rows = Int(stride) * Int(height)
        let slotBytes = (rows + page - 1) / page * page
        return (slotBytes, page + Int(slots) * slotBytes)
    }
}

/// A frame the recording copied into a slot. The slot is the reader's until
/// it releases it through the ring.
package struct ControlRecordedFrame: Codable, Equatable, Sendable {
    package var slot: UInt32
    /// The output's number for the frame: each frame it shows is one more
    /// than the frame before, so a gap counts the frames not recorded.
    package var frame: UInt64
    /// The presentation that showed the frame; nil when its flip's time was
    /// unusable or the output had not presented yet.
    package var presentation: ControlPresentation?
    /// Whether the frame was a client buffer scanned out directly.
    package var directScanout: Bool

    package init(
        slot: UInt32, frame: UInt64, presentation: ControlPresentation?, directScanout: Bool
    ) {
        self.slot = slot
        self.frame = frame
        self.presentation = presentation
        self.directScanout = directScanout
    }
}
