import Glibc
package import NucleusControlProtocol
import NucleusIPCTransportC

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
