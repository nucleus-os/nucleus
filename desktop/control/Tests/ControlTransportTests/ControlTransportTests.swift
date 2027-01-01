import Glibc
import ControlProtocol
import ControlTransport
import BitmeadowPresentation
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
            unsafe pwrite(descriptor, $0.baseAddress!, 48, off_t(compositor.offset(ofSlot: 1)))
        }
        #expect(written == 48)
        #expect(unsafe Array(reader.rows(1)) == rows)
        #expect(unsafe Array(reader.rows(0)) == [UInt8](repeating: 0, count: 48))

        reader.release(1)
        #expect(compositor.isFree(1))
        #expect(compositor.offset(ofSlot: 1) == ControlRecording.headerBytes + reader.slotBytes)
        #expect(reader.slotBytes % 4096 == 0)
    }

    @Test func aReaderCannotResizeTheRingOrSubstituteMutableStorage() throws {
        var recording = ControlRecording(
            output: OutputID(rawValue: 1), width: 6, height: 2, stride: 24, slots: 3)
        let (ring, descriptor) = try #require(ControlRecordingRing.create(recording))
        defer { close(descriptor) }
        let bytes = try #require(recording.layout?.ringBytes)
        #expect(ftruncate(descriptor, off_t(bytes - 1)) == -1)
        #expect(ftruncate(descriptor, off_t(bytes + 1)) == -1)
        #expect(ring.isFree(2))
        guard let file = unsafe tmpfile() else {
            Issue.record("Could not create a resizable backing file")
            return
        }
        defer { unsafe fclose(file) }
        let mutable = unsafe fileno(file)
        #expect(ftruncate(mutable, off_t(bytes)) == 0)
        #expect(ControlRecordingRing(recording: recording, descriptor: mutable) == nil)
        recording.slots += 1
        #expect(ControlRecordingRing(recording: recording, descriptor: descriptor) == nil)
    }

    @Test func invalidRecordingGeometryFailsBeforeAllocation() {
        var recording = ControlRecording(
            output: OutputID(rawValue: 1), width: 6, height: 2, stride: 23, slots: 3)
        #expect(ControlRecordingRing.create(recording) == nil)
        recording.stride = .max
        recording.height = .max
        #expect(ControlRecordingRing.create(recording) == nil)
        recording.height = 100_000_000
        recording.slots = ControlRecordRequest.maximumSlots
        #expect(ControlRecordingRing.create(recording) == nil)
    }
}
