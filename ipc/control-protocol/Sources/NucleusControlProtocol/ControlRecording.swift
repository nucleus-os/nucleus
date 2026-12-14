import Glibc
package import NucleusPresentation
import NucleusIPCTransportC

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

    /// The bytes each slot takes in the ring.
    package var slotBytes: Int {
        let rows = Int(stride) * Int(height)
        let page = Self.headerBytes
        return (rows + page - 1) / page * page
    }

    /// The ring's whole length.
    package var ringBytes: Int { Self.headerBytes + Int(slots) * slotBytes }

    /// Where slot `slot`'s rows start in the ring.
    package func offset(ofSlot slot: UInt32) -> Int {
        Self.headerBytes + Int(slot) * slotBytes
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

/// A recording's ring, mapped. The compositor claims a free slot before it
/// copies a frame into it, and the reader releases the slot once it has read
/// the frame: each state word changes hands with release and acquire
/// ordering, so neither side touches rows the other still owns.
@safe package final class ControlRecordingRing: @unchecked Sendable {
    package let recording: ControlRecording
    private let base: UnsafeMutableRawPointer
    private let length: Int

    private static let free: UInt32 = 0
    private static let claimed: UInt32 = 1

    /// Map `descriptor`, which holds `recording`'s ring; nil when it does
    /// not. The caller keeps the descriptor.
    package init?(recording: ControlRecording, descriptor: Int32) {
        guard recording.slots > 0, recording.slots <= ControlRecordRequest.maximumSlots
        else { return nil }
        var metadata = stat()
        guard unsafe fstat(descriptor, &metadata) == 0,
            Int(metadata.st_size) >= recording.ringBytes
        else { return nil }
        let result: UnsafeMutableRawPointer? = unsafe mmap(
            nil, recording.ringBytes, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0)
        guard let mapped = unsafe result,
            unsafe mapped != UnsafeMutableRawPointer(bitPattern: -1)
        else { return nil }
        self.recording = recording
        unsafe self.base = mapped
        self.length = recording.ringBytes
    }

    deinit {
        unsafe munmap(base, length)
    }

    /// A new ring for `recording`, every slot free, and the memfd that holds
    /// it, which the caller owns.
    package static func create(
        _ recording: ControlRecording
    ) -> (ring: ControlRecordingRing, descriptor: Int32)? {
        let descriptor = unsafe nucleus_ipc_memfd("nucleus-recording")
        guard descriptor >= 0 else { return nil }
        guard ftruncate(descriptor, off_t(recording.ringBytes)) == 0,
            let ring = ControlRecordingRing(recording: recording, descriptor: descriptor)
        else {
            close(descriptor)
            return nil
        }
        return (ring, descriptor)
    }

    /// Whether `slot` is free for the compositor to claim.
    package func isFree(_ slot: UInt32) -> Bool {
        unsafe nucleus_ipc_load_acquire_u32(state(slot)) == Self.free
    }

    /// The compositor takes `slot` to copy a frame into.
    package func claim(_ slot: UInt32) {
        unsafe nucleus_ipc_store_release_u32(state(slot), Self.claimed)
    }

    /// Hand `slot` back: the reader is done with its frame, or the
    /// compositor's copy into it failed.
    package func release(_ slot: UInt32) {
        unsafe nucleus_ipc_store_release_u32(state(slot), Self.free)
    }

    /// The rows of the frame in `slot`, for the reader that holds it.
    package func rows(_ slot: UInt32) -> UnsafeRawBufferPointer {
        precondition(slot < recording.slots)
        return unsafe UnsafeRawBufferPointer(
            start: base + recording.offset(ofSlot: slot),
            count: Int(recording.stride) * Int(recording.height))
    }

    private func state(_ slot: UInt32) -> UnsafeMutablePointer<UInt32> {
        precondition(slot < recording.slots)
        return unsafe base.assumingMemoryBound(to: UInt32.self) + Int(slot)
    }
}
