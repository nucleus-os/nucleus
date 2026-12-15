import Glibc
import NucleusControlProtocol
import NucleusControlTransport
import NucleusPresentation
import Testing

@Suite struct ControlTransportTests {
    @Test func aRingSlotPassesBetweenTheCompositorAndTheReader() throws {
        let recording = ControlRecording(
            output: OutputID(rawValue: 1), width: 6, height: 2, stride: 24, slots: 3)
        let (compositor, descriptor) = try #require(ControlRecordingRing.create(recording))
        defer { close(descriptor) }
        let reader = try #require(
            ControlRecordingRing(recording: recording, descriptor: descriptor))
        #expect((0..<3).allSatisfy { compositor.isFree($0) })

        compositor.claim(1)
        #expect(!compositor.isFree(1) && compositor.isFree(0) && compositor.isFree(2))
        // The compositor's copy writes the slot through the memfd.
        let rows = [UInt8](repeating: 0x5a, count: 48)
        let written = rows.withUnsafeBytes {
            unsafe pwrite(descriptor, $0.baseAddress!, 48, off_t(recording.offset(ofSlot: 1)))
        }
        #expect(written == 48)
        #expect(unsafe Array(reader.rows(1)) == rows)
        #expect(unsafe Array(reader.rows(0)) == [UInt8](repeating: 0, count: 48))

        reader.release(1)
        #expect(compositor.isFree(1))
        #expect(recording.offset(ofSlot: 1) == ControlRecording.headerBytes + recording.slotBytes)
        #expect(recording.slotBytes % 4096 == 0)
    }

    @Test func aRingThatDoesNotHoldItsSlotsIsRefused() throws {
        let recording = ControlRecording(
            output: OutputID(rawValue: 1), width: 6, height: 2, stride: 24, slots: 3)
        let (ring, descriptor) = try #require(ControlRecordingRing.create(recording))
        _ = ring
        defer { close(descriptor) }
        #expect(ftruncate(descriptor, off_t(recording.ringBytes - 1)) == 0)
        #expect(ControlRecordingRing(recording: recording, descriptor: descriptor) == nil)
    }
}
