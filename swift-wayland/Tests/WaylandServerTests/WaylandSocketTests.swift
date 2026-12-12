import Glibc
import Testing
import WaylandWire

@testable import WaylandServer

@MainActor
extension WaylandResourceOwnershipTests {
    private func sockets() throws -> [Int32] {
        var fds: [Int32] = [-1, -1]
        try #require(
            unsafe socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0, &fds)
                == 0)
        return fds
    }

    @Test func receivedRightsAreOrderedAndCloseOnExec() throws {
        let pair = try sockets()
        defer { for fd in pair { _ = close(fd) } }
        var incoming = WaylandRights()
        var bytes = [UInt8](repeating: 0, count: 8)
        let empty = WaylandSocket.receive(
            pair[0], into: &bytes, limit: 8, rights: &incoming, credit: 2)
        #expect(empty == .blocked)
        for marker: UInt8 in [42, 71] {
            let pipe = try sockets()
            var out = WaylandRights()
            out.append(WaylandOwnedFileDescriptor(pipe[1]))
            var value = marker
            try #require(unsafe Glibc.write(pipe[0], &value, 1) == 1)
            _ = close(pipe[0])
            let sent = WaylandSocket.send(pair[1], bytes: [marker][...], rights: out)
            try #require(sent == .progress(1))
            let read = WaylandSocket.receive(
                pair[0], into: &bytes, limit: 1, rights: &incoming, credit: 1)
            try #require(read == .progress(1))
            #expect(bytes[0] == marker)
        }
        for marker: UInt8 in [42, 71] {
            guard let fd = incoming.take() else {
                Issue.record("Lost a received right")
                return
            }
            #expect(fcntl(fd.rawValue, F_GETFD) & FD_CLOEXEC != 0)
            var byte: UInt8 = 0
            #expect(unsafe Glibc.read(fd.rawValue, &byte, 1) == 1)
            #expect(byte == marker)
        }
        #expect(incoming.count == 0)
    }

    @Test(arguments: [0, 1, 2, 3])
    func excessRightsCloseEveryDeliveredDescriptor(credit: Int) throws {
        let pair = try sockets()
        defer { for fd in pair { _ = close(fd) } }
        let witness = try sockets()
        defer { _ = close(witness[0]) }
        do {
            var out = WaylandRights()
            out.append(WaylandOwnedFileDescriptor(witness[1]))
            for _ in 1..<4 {
                let copy = dup(witness[1])
                try #require(copy >= 0)
                out.append(WaylandOwnedFileDescriptor(copy))
            }
            let sent = WaylandSocket.send(pair[1], bytes: [1][...], rights: out)
            try #require(sent == .progress(1))
        }
        var incoming = WaylandRights()
        var byte: [UInt8] = [0]
        let result = WaylandSocket.receive(
            pair[0], into: &byte, limit: 1, rights: &incoming, credit: credit)
        #expect(result == .failed(EMSGSIZE))
        #expect(incoming.count == 0)
        #expect(unsafe recv(witness[0], &byte, 1, Int32(MSG_DONTWAIT)) == 0)
    }
}

extension WaylandResourceOwnershipTests {
    @Test(arguments: 1...12)
    func shortWriteRetiresOnlyAttachedRights(boundary: Int) throws {
        var queue = WaylandOutputQueue()
        let pair = try sockets()
        defer { for fd in pair { _ = close(fd) } }
        var expected: [UInt8] = []
        for id: UInt32 in [1, 2] {
            let batch = try WireCodec.encode(
                sender: id, opcode: 0, signature: [.uint, .descriptor],
                values: [.uint(id), .descriptor(0)], byteCredit: 12, descriptorCredit: 1)
            expected += batch.bytes
            var rights = WaylandRights()
            let copy = dup(pair[1])
            try #require(copy >= 0)
            rights.append(WaylandOwnedFileDescriptor(copy))
            try queue.append(batch, rights: rights, byteCredit: 12, rightCredit: 1)
        }
        for fault in [WaylandSocketResult.interrupted, .blocked] {
            let result = queue.write(limit: 24) { bytes, rights in
                #expect(rights.count == 1)
                #expect(bytes.count == 12)
                return fault
            }
            #expect(result == fault)
            #expect(queue.rightCount == 2)
            #expect(queue.byteCount == 24)
        }
        var observed: [UInt8] = []
        var transferred: [Int] = []
        while queue.byteCount > 0 {
            let result = queue.write(limit: 24) { bytes, rights in
                if rights.count > 0 { transferred.append(observed.count) }
                let count = min(bytes.count, boundary)
                observed.append(contentsOf: bytes.prefix(count))
                return .progress(count)
            }
            guard case .progress = result else {
                Issue.record("Output did not progress")
                return
            }
        }
        #expect(observed == expected)
        #expect(transferred == [0, 12])
        #expect(queue.rightCount == 0)
    }
}

extension WaylandResourceOwnershipTests {
    @Test func earlyRightsWaitForTheirSignatureAcrossFragmentedReads() throws {
        let pair = try sockets()
        defer { for fd in pair { _ = close(fd) } }
        let plain = try WireCodec.encode(
            sender: 1, opcode: 0, signature: [], values: [],
            byteCredit: 8, descriptorCredit: 0)
        let withFD = try WireCodec.encode(
            sender: 2, opcode: 1, signature: [.descriptor],
            values: [.descriptor(0)], byteCredit: 8, descriptorCredit: 1)
        var input = WaylandInputQueue()
        var outgoing = WaylandRights()
        let copy = dup(pair[0])
        try #require(copy >= 0)
        outgoing.append(WaylandOwnedFileDescriptor(copy))
        let sent = WaylandSocket.send(
            pair[1], bytes: (plain.bytes + withFD.bytes)[...], rights: outgoing)
        try #require(sent == .progress(16))
        let first = input.read(pair[0], limit: 11, credit: 1)
        try #require(first == .progress(11))
        let firstHeader = try input.peek()
        #expect(firstHeader?.sender == 1)
        let request = try input.take([])
        #expect(request.rights.count == 0)
        #expect(input.rightCount == 1)
        let more = input.hasWork
        #expect(more)
        let partial = try input.peek()
        #expect(partial == nil)
        let waiting = !input.hasWork
        #expect(waiting)
        let rest = input.read(pair[0], limit: 8, credit: 0)
        try #require(rest == .progress(5))
        let next = try input.peek()
        #expect(next?.sender == 2)
        var second = try input.take([.descriptor])
        #expect(second.values == [.descriptor(0)])
        guard let received = second.rights.take() else {
            Issue.record("Early right was lost")
            return
        }
        #expect(fcntl(received.rawValue, F_GETFD) == FD_CLOEXEC)
        try input.finish()
    }
}
