import Glibc
import Testing
import WaylandProtocolTypes

@testable import WaylandServer

@MainActor
@Suite
struct WaylandTypedRequestValueTests {
    @Test
    func protocolValuesPreserveUnknownEnumValuesAndOptionBits() {
        let unknownMode = XdgToplevelState(rawValue: 0xFFFF_FFFE)
        #expect(unknownMode.rawValue == 0xFFFF_FFFE)

        let unknownActions = WlDataDeviceManagerDndAction(rawValue: 1 << 31)
        #expect(unknownActions.rawValue == 1 << 31)
        #expect(!unknownActions.contains(.copy))
        #expect(unknownActions.union(.copy).rawValue == (1 << 31) | 1)
    }

    @Test
    func arrayViewHandlesEmptyAlignedAndMalformedStorage() {
        let emptyView = WaylandArrayView(RawSpan())
        let emptyIsEmpty = emptyView.isEmpty
        let emptyElements = emptyView.copiedElements(of: UInt32.self)
        #expect(emptyIsEmpty)
        #expect(emptyElements == [])

        let data: [UInt8] = [0xff, 0x40, 0x30, 0x20, 0x10, 0x80, 0x70, 0x60, 0x50]
        let slice = data.dropFirst()
        let unaligned = WaylandArrayView(slice.span.bytes)
        let words = unaligned.copiedElements(of: UInt32.self)
        #expect(words == [0x1020_3040, 0x5060_7080])

        let short = data.prefix(3)
        let malformedView = WaylandArrayView(short.span.bytes)
        let malformedByteCount = malformedView.byteCount
        let malformedElements = malformedView.copiedElements(of: UInt32.self)
        #expect(malformedByteCount == 3)
        #expect(malformedElements == nil)
    }

    @Test
    func ownedFileDescriptorClosesUnlessConsumed() throws {
        let automatic = dup(STDIN_FILENO)
        try #require(automatic >= 0)
        do {
            let owned = WaylandOwnedFileDescriptor(automatic)
            #expect(owned.rawValue == automatic)
        }
        #expect(fcntl(automatic, F_GETFD) == -1)
        #expect(errno == EBADF)

        let transferred = dup(STDIN_FILENO)
        try #require(transferred >= 0)
        let taken: Int32
        do {
            let owned = WaylandOwnedFileDescriptor(transferred)
            taken = owned.take()
        }
        #expect(taken == transferred)
        #expect(fcntl(taken, F_GETFD) >= 0)
        _ = close(taken)
    }
}
