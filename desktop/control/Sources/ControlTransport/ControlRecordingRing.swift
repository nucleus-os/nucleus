import Glibc
package import ControlProtocol
import IPCTransportC

/// A recording's ring, mapped. The compositor claims a free slot before it
/// copies a frame into it, and the reader releases the slot once it has read
/// the frame: each state word changes hands with release and acquire
/// ordering, so neither side touches rows the other still owns.
@safe package final class ControlRecordingRing: @unchecked Sendable {
    package let recording: ControlRecording
    private let base: UnsafeMutableRawPointer
    private let length: Int
    package let slotBytes: Int

    private static let free: UInt32 = 0
    private static let claimed: UInt32 = 1

    /// Map `descriptor`, which holds `recording`'s ring; nil when it does
    /// not. The caller keeps the descriptor.
    package init?(recording: ControlRecording, descriptor: Int32) {
        // Check seals before size. A client shrinking an existing mapping
        // could otherwise fault the compositor on its next slot access.
        guard let layout = recording.layout, bitmeadow_ipc_has_fixed_size(descriptor) != 0
        else { return nil }
        var metadata = stat()
        guard unsafe fstat(descriptor, &metadata) == 0,
            Int(metadata.st_size) == layout.ringBytes
        else { return nil }
        let result: UnsafeMutableRawPointer? = unsafe mmap(
            nil, layout.ringBytes, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0)
        guard let mapped = unsafe result,
            unsafe mapped != UnsafeMutableRawPointer(bitPattern: -1)
        else { return nil }
        self.recording = recording
        unsafe self.base = mapped
        self.length = layout.ringBytes
        self.slotBytes = layout.slotBytes
    }

    deinit {
        unsafe munmap(base, length)
    }

    /// A new ring for `recording`, every slot free, and the memfd that holds
    /// it, which the caller owns.
    package static func create(
        _ recording: ControlRecording
    ) -> (ring: ControlRecordingRing, descriptor: Int32)? {
        guard let layout = recording.layout else { return nil }
        let descriptor = unsafe bitmeadow_ipc_fixed_memfd(
            "bitmeadow-recording", Int64(layout.ringBytes))
        guard descriptor >= 0 else { return nil }
        guard let ring = ControlRecordingRing(recording: recording, descriptor: descriptor) else {
            close(descriptor)
            return nil
        }
        return (ring, descriptor)
    }

    /// Whether `slot` is free for the compositor to claim.
    package func isFree(_ slot: UInt32) -> Bool {
        unsafe bitmeadow_ipc_load_acquire_u32(state(slot)) == Self.free
    }

    /// The compositor takes `slot` to copy a frame into.
    package func claim(_ slot: UInt32) {
        unsafe bitmeadow_ipc_store_release_u32(state(slot), Self.claimed)
    }

    /// Hand `slot` back: the reader is done with its frame, or the
    /// compositor's copy into it failed.
    package func release(_ slot: UInt32) {
        unsafe bitmeadow_ipc_store_release_u32(state(slot), Self.free)
    }

    package func offset(ofSlot slot: UInt32) -> Int {
        precondition(slot < recording.slots)
        return ControlRecording.headerBytes + Int(slot) * slotBytes
    }

    /// The rows of the frame in `slot`, for the reader that holds it.
    package func rows(_ slot: UInt32) -> UnsafeRawBufferPointer {
        return unsafe UnsafeRawBufferPointer(
            start: base + offset(ofSlot: slot),
            count: Int(recording.stride) * Int(recording.height))
    }

    private func state(_ slot: UInt32) -> UnsafeMutablePointer<UInt32> {
        precondition(slot < recording.slots)
        return unsafe base.assumingMemoryBound(to: UInt32.self) + Int(slot)
    }
}
