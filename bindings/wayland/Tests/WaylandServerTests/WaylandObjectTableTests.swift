import Glibc
import Testing
import WaylandServerDispatch
@testable import WaylandServer

@MainActor
extension WaylandResourceOwnershipTests {
    private final class Record: WaylandResourceOwnerLifetime {
        let key: WaylandObjectIdentity
        var peer: WaylandObjectIdentity?
        var descriptor: WaylandOwnedFileDescriptor?
        let cleanup: (WaylandObjectIdentity) -> Void
        init(_ key: WaylandObjectIdentity, cleanup: @escaping (WaylandObjectIdentity) -> Void) {
            self.key = key
            self.cleanup = cleanup
        }
        func willDestroyResourceOwner() { cleanup(key) }
    }

    private final class History {
        var deleted: [UInt32] = []
        var destroyed: [UInt32] = []
    }

    private func table(_ history: History, limit: Int = 16, budget: WaylandObjectBudget? = nil)
        throws -> WaylandObjectTable
    {
        let id = try #require(WaylandClientID())
        let table = WaylandObjectTable(
            client: id, budget: budget ?? WaylandObjectBudget(limit: 32), limit: limit
        ) {
            history.deleted.append($0)
        }
        _ = try table.create(id: 1, interface: WlDisplayServer.self, version: 1) { key in
            let owner = Record(key) { history.destroyed.append($0.id) }
            return WaylandDispatchBox(owner: owner, handler: owner)
        }
        return table
    }

    private func callback(
        _ table: WaylandObjectTable, _ id: UInt32?, _ history: History,
        cleanup: @escaping (WaylandObjectIdentity) -> Void = { _ in }
    ) throws -> WaylandObjectIdentity {
        try table.create(id: id, interface: WlCallbackServer.self, version: 1) { key in
            let owner = Record(key) {
                history.destroyed.append($0.id)
                cleanup($0)
            }
            return WaylandDispatchBox(owner: owner, handler: owner)
        }
    }

    @Test func immediateSyncReusesOnlyVacantIDsAndPaysForSlots() throws {
        let history = History()
        let budget = WaylandObjectBudget(limit: 3)
        let objects = try table(history, limit: 3, budget: budget)
        #expect(throws: WaylandObjectTable.Failure.invalidID) { try objects.consumeSyncID(3) }
        try objects.consumeSyncID(2)
        #expect(objects.identity(2) == nil)
        #expect(budget.count == 2)
        let callback = try callback(objects, 2, history)
        #expect(throws: WaylandObjectTable.Failure.invalidID) { try objects.consumeSyncID(2) }
        #expect(callback.isLive)
        try objects.consumeSyncID(3)
        #expect(throws: WaylandObjectTable.Failure.capacity) { try objects.consumeSyncID(4) }
        #expect(callback.destroy())
        try objects.consumeSyncID(2)
        #expect(!callback.isLive)
        #expect(objects.liveCount == 1)
        objects.disconnect()
        #expect(budget.count == 0)
    }

    @Test func denseNamespacesAndReservations() throws {
        let history = History()
        let budget = WaylandObjectBudget(limit: 5)
        let first = try table(history, limit: 4, budget: budget)
        let second = try table(history, budget: budget)
        let base = WaylandObjectTable.serverBase
        for id: UInt32 in [0, 1, 3, base - 1, base, .max] {
            #expect(throws: WaylandObjectTable.Failure.invalidID) {
                try callback(first, id, history)
            }
        }
        #expect(throws: WaylandObjectTable.Failure.invalidVersion) {
            try first.create(id: 2, interface: WlCallbackServer.self, version: 2) { _ in nil }
        }
        do {
            _ = try first.create(id: 2, interface: WlCallbackServer.self, version: 1) { key in
                #expect(!key.isLive)
                #expect(throws: WaylandObjectTable.Failure.occupied) {
                    try callback(first, 2, history)
                }
                return nil
            }
            Issue.record("failed construction published a slot")
        } catch {
            #expect(error == .unfulfilled)
        }
        #expect(throws: WaylandObjectTable.Failure.invalidID) {
            try callback(first, 3, history)
        }
        let old = try callback(first, 2, history)
        let server = try callback(first, nil, history)
        #expect(server.id == base)
        #expect(
            first.owner(old, interface: WlCallbackServer.self, since: 1, as: Record.self) != nil)
        #expect(first.owner(old, interface: WlSurfaceServer.self, since: 1, as: Record.self) == nil)
        #expect(
            first.owner(old, interface: WlCallbackServer.self, since: 2, as: Record.self) == nil)
        #expect(
            second.owner(old, interface: WlCallbackServer.self, since: 1, as: Record.self) == nil)
        #expect(!second.destroy(old))
        #expect(old.destroy())
        #expect(!old.destroy())
        #expect(server.destroy())
        #expect(history.deleted == [2])
        let current = try callback(first, 2, history)
        let nextServer = try callback(first, nil, history)
        #expect(nextServer.id == base && !server.isLive)
        #expect(current.isLive && !old.isLive)
        #expect(!first.dispatch(old) { _ in Issue.record("stale dispatch") })
        _ = try callback(first, 3, history)
        #expect(throws: WaylandObjectTable.Failure.capacity) { try callback(first, 4, history) }
        #expect(throws: WaylandObjectTable.Failure.capacity) { try callback(second, 2, history) }
        #expect(budget.peak == 5)
        first.disconnect()
        #expect(budget.count == 1)
        _ = try callback(second, 2, history)
        second.disconnect()
        #expect(budget.count == 0)
    }

    @Test func retainedIdentitiesDoNotKeepTheirTableAliveOrAffectAnotherClient() throws {
        let history = History()
        let survivor = try table(history)
        let other = try callback(survivor, 2, history)
        let retained: WaylandObjectIdentity
        weak var released: WaylandObjectTable?
        do {
            let connection = try table(history)
            released = connection
            retained = try callback(connection, 2, history)
            #expect(!survivor.destroy(retained))
            #expect(retained.isLive && other.isLive)
        }
        #expect(released == nil)
        #expect(!retained.isValid)
        #expect(!retained.destroy())
        #expect(history.destroyed == [1, 2])
        #expect(other.isLive)
        #expect(other.destroy())
        #expect(history.deleted == [2])
    }

    @Test func nestedDestructionAndDeferredDisconnect() throws {
        let history = History()
        let connection = try table(history)
        let server = try callback(connection, nil, history)
        let first = try callback(connection, 2, history) { key in
            #expect(!key.isLive)
            #expect(!key.destroy())
            #expect(server.destroy())
        }
        let second = try callback(connection, 3, history)
        let last = try callback(connection, nil, history)
        let a = try #require(
            connection.owner(first, interface: WlCallbackServer.self, since: 1, as: Record.self))
        let b = try #require(
            connection.owner(second, interface: WlCallbackServer.self, since: 1, as: Record.self))
        a.peer = second
        b.peer = first
        let sent = connection.dispatch(first) { _ in
            #expect(first.destroy())
            #expect(history.deleted == [2])
            #expect(history.destroyed == [2, server.id])
            let dispatched = connection.dispatch(second) { _ in
                connection.disconnect()
                #expect(!last.isLive)
                #expect(
                    !connection.dispatch(second) { _ in Issue.record("dispatch after failure") })
                #expect(throws: WaylandObjectTable.Failure.closed) {
                    try callback(connection, 4, history)
                }
            }
            #expect(dispatched)
            #expect(history.destroyed == [2, server.id])
        }
        #expect(sent)
        #expect(history.destroyed == [2, server.id, 1, 3, last.id])
        #expect(history.deleted == [2])
        #expect(connection.liveCount == 0)
        connection.disconnect()
        #expect(history.destroyed.count == 5)
    }

    @Test func releaseCyclicHandlesAndOwnedRights() throws {
        let history = History()
        let connection = try table(history)
        let first = try callback(connection, 2, history)
        let second = try callback(connection, 3, history)
        var fds: [Int32] = [-1, -1]
        try #require(unsafe pipe2(&fds, O_NONBLOCK | O_CLOEXEC) == 0)
        defer { close(fds[0]) }
        weak var a: Record?
        weak var b: Record?
        do {
            let left = try #require(
                connection.owner(first, interface: WlCallbackServer.self, since: 1, as: Record.self)
            )
            let right = try #require(
                connection.owner(
                    second, interface: WlCallbackServer.self, since: 1, as: Record.self))
            left.peer = second
            right.peer = first
            left.descriptor = WaylandOwnedFileDescriptor(fds[1])
            a = left
            b = right
        }
        #expect(a != nil && b != nil)
        var byte: UInt8 = 0
        let waiting = unsafe read(fds[0], &byte, 1)
        let reason = errno
        #expect(waiting == -1 && reason == EAGAIN)
        connection.disconnect()
        connection.disconnect()
        #expect(a == nil && b == nil)
        let eof = unsafe read(fds[0], &byte, 1)
        #expect(eof == 0)
        #expect(history.destroyed == [1, 2, 3])
        #expect(history.deleted.isEmpty)
    }
}

extension WaylandResourceOwnershipTests {
    @Test func cleanupYieldsWithoutReleasingCapacityOrRevivingHandles() throws {
        let history = History()
        let budget = WaylandObjectBudget(limit: 256)
        let first = try table(history, limit: 256, budget: budget)
        for id: UInt32 in 2...65 { _ = try callback(first, id, history) }
        let server = try callback(first, nil, history)
        #expect(budget.count == 128)
        first.scheduleDisconnect()
        #expect(!server.isLive)
        #expect(!first.drain(upTo: 32))
        #expect(history.destroyed == Array(1...32).map(UInt32.init))
        #expect(budget.count == 128)
        #expect(!first.drain(upTo: 32))
        #expect(first.drain(upTo: 32))
        #expect(history.destroyed == Array(1...65).map(UInt32.init) + [server.id])
        #expect(history.deleted.isEmpty)
        #expect(budget.count == 0)
    }
}
