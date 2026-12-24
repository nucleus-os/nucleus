import Glibc
import WaylandWire

/// Bound once at resource creation. The two closures capture the same
/// typed implementation. Dispatch needs no cast or global handler map.
@MainActor
package struct WaylandMethods {
    let signature: (UInt16, Int32) -> [WireKind]?
    let invoke:
        (WaylandServerConnection, WaylandObjectIdentity, consuming WaylandInputQueue.Request) ->
            Void
}

@MainActor
final class WaylandServerConnection: WaylandScheduler.Source {
    enum End: Equatable {
        case peer, local, capacity, transport(Int32), wire(WireFailure), invalidObject,
            protocolError
    }

    private weak var scheduler: WaylandScheduler?
    private var filePending = false

    func startFile(_ source: any WaylandScheduler.Source, ordered: Bool) -> Bool {
        guard end == nil, !filePending, let scheduler,
            descriptors.credit(upTo: 1) > 0, scheduler.add(source) != nil
        else { return false }
        descriptors.acquired(1)
        filePending = ordered
        return true
    }

    func finishFile() {
        filePending = false
        wake()
    }
    private var token: UInt64?
    private var socket: WaylandOwnedFileDescriptor?
    let accounts: WaylandAccounts
    let credentials: WaylandCredentials
    let objects: WaylandObjectTable
    /// Fan-out continuations and events produced while a continuation is
    /// pending share a FIFO. A sync request cannot pass either kind of work.
    private var batches: [() -> Bool] = []
    private var delivering = false
    private var delayedRights = 0

    @MainActor private final class DelayedFrame {
        let batch: WireBatch
        var rights: WaylandRights
        init(_ batch: WireBatch, _ rights: consuming WaylandRights) {
            self.batch = batch
            self.rights = rights
        }
    }
    private var input = WaylandInputQueue()
    /// Whether the socket can hold input no read has reached: set when it
    /// turns readable, until a read takes all there is. The host hears of new
    /// input alone, so what a turn leaves unread needs a turn of its own.
    private var socketMayHoldInput = false
    private var output = WaylandOutputQueue()
    private(set) var end: End?
    private(set) var wantsWrite = false
    private var active = false
    private let descriptors: WaylandDescriptorBudget
    private let rightsPerTurn: Int
    private var outputReservation = 0
    private static var terminalBytes: Int { 256 }
    var descriptor: Int32 { socket?.rawValue ?? -1 }
    var client: WaylandClientID { objects.client }

    init?(
        socket: consuming WaylandOwnedFileDescriptor, scheduler: WaylandScheduler,
        display: WaylandAccounts, slots: WaylandObjectBudget,
        limits: [WaylandAccounts.Item: Int] = [:], objectLimit: Int = 16384
    ) {
        let accounts = WaylandAccounts(parent: display, limits: limits)
        guard accounts.reserve(.connections),
            accounts.reserve(.input, WireHeader.maximumSize * 2),
            accounts.reserve(.terminalBytes, Self.terminalBytes),
            let credentials = WaylandCredentials(socket.rawValue),
            let id = WaylandClientID()
        else { return nil }
        descriptors = scheduler.descriptors
        rightsPerTurn = scheduler.rightsPerTurn
        self.accounts = accounts
        self.credentials = credentials
        self.socket = consume socket
        self.scheduler = scheduler
        let deletion = Deletion()
        objects = WaylandObjectTable(client: id, budget: slots, limit: objectLimit) {
            deletion.connection?.sendWord(sender: 1, opcode: 1, value: $0)
        }
        deletion.connection = self
        objects.connection = self
        guard let token = scheduler.add(self) else { return nil }
        self.token = token
    }

    private final class Deletion {
        weak var connection: WaylandServerConnection?
    }

    private func wake() {
        guard !active, let scheduler, let token else { return }
        do { try scheduler.schedule(token) } catch { scheduler.remove(token) }
    }

    func sendWord(sender: UInt32, opcode: UInt16, value: UInt32) {
        guard end == nil else { return }
        if !delivering && !batches.isEmpty {
            send(sender: sender, opcode: opcode, signature: [.uint], values: [.uint(value)])
            return
        }
        do {
            try ensureOutputSpace(12)
            output.appendUInt(sender: sender, opcode: opcode, value: value)
            if !wantsWrite { wake() }
        } catch { fail(.capacity) }
    }

    func send(
        sender: UInt32, opcode: UInt16, signature: [WireKind], values: [WireValue],
        rights: consuming WaylandRights = WaylandRights(), transfer: WaylandCharge? = nil
    ) {
        guard end == nil else { return }
        do {
            try enqueue(
                sender: sender, opcode: opcode, signature: signature, values: values,
                rights: rights,
                transfer: transfer
            )
            if !wantsWrite { wake() }
        } catch {
            fail(.capacity)
        }
    }

    private func enqueue(
        sender: UInt32, opcode: UInt16, signature: [WireKind], values: [WireValue],
        rights: consuming WaylandRights, transfer: WaylandCharge?
    ) throws(WireFailure) {
        let credit = rights.count == 0 ? 0 : min(accounts.credit(.rights), rightsPerTurn)
        if !delivering && !batches.isEmpty {
            let batch = try WireCodec.encode(
                sender: sender, opcode: opcode, signature: signature,
                values: values, byteCredit: accounts.credit(.output), descriptorCredit: credit)
            guard batch.descriptorCount == rights.count,
                let charge = WaylandCharge(accounts, .output, batch.bytes.count),
                accounts.reserve(.rights, rights.count)
            else { throw .capacity }
            delayedRights += rights.count
            let frame = DelayedFrame(batch, rights)
            enqueueBatch { [weak self, charge] in
                guard let self else { return true }
                withExtendedLifetime(charge) {
                    // Keep the charge until the bytes have moved to the
                    // ordinary queue. Reserve its capacity before copying.
                    let count = frame.batch.bytes.count
                    let available = self.outputReservation - self.output.byteCount
                    if count > available {
                        self.output.reserve(self.outputReservation + count)
                        self.outputReservation += count
                        charge.transfer()
                    }
                    self.delayedRights -= frame.rights.count
                    let rights = frame.rights.takePrefix(frame.rights.count)
                    do {
                        try self.output.append(
                            frame.batch, rights: rights, byteCredit: count,
                            rightCredit: frame.batch.descriptorCount, transfer: transfer)
                    } catch {
                        self.accounts.release(.rights, frame.batch.descriptorCount)
                        self.fail(.capacity)
                    }
                }
                return true
            }
            return
        }
        let available = outputReservation - output.byteCount
        let batch = try WireCodec.encode(
            sender: sender, opcode: opcode, signature: signature,
            values: values, byteCredit: available + accounts.credit(.output),
            descriptorCredit: credit)
        guard batch.descriptorCount == rights.count else { throw .wrongSignature }
        try ensureOutputSpace(batch.bytes.count)
        guard accounts.reserve(.rights, rights.count) else { throw .capacity }
        try output.append(
            batch, rights: rights, byteCredit: outputReservation - output.byteCount,
            rightCredit: credit, transfer: transfer)
    }

    private func ensureOutputSpace(_ count: Int) throws(WireFailure) {
        let available = outputReservation - output.byteCount
        guard count > available else { return }
        let grow = min(
            accounts.credit(.output),
            max(count - available, WireHeader.maximumSize, outputReservation))
        guard grow >= count - available, accounts.reserve(.output, grow) else { throw .capacity }
        outputReservation += grow
        output.reserve(outputReservation)
    }

    /// Called only from the head of the ordered registry queue. Reuse the
    /// immutable payload while charging the full size to each recipient.
    func announce(_ event: WaylandDirectory.Selection, registry: UInt32) {
        precondition(delivering)
        guard end == nil else { return }
        do {
            try ensureOutputSpace(event.bytes)
            output.announce(event, registry: registry)
        } catch {
            fail(.capacity)
        }
    }

    func fail(_ reason: End, object: UInt32 = 1, code: UInt32? = nil, message: String = "") {
        guard end == nil else { return }
        end = reason
        // The terminal frame has its own bounded reserve even if ordinary
        // event credit ran out. Never overwrite a partially written frame.
        if let code = code ?? (reason == .capacity ? 2 : nil) {
            let text = reason == .capacity ? "Resource limit reached" : message
            if let frame = try? WireCodec.encode(
                sender: 1, opcode: 0,
                signature: [.object(nullable: false), .uint, .string(nullable: false)],
                values: [.object(object), .uint(code), .string(text)],
                byteCredit: Self.terminalBytes, descriptorCredit: 0)
            {
                output.reserve(output.byteCount + frame.bytes.count)
                try? output.append(
                    frame, rights: WaylandRights(), byteCredit: Self.terminalBytes, rightCredit: 0)
            }
        }
        wake()
    }

    private func dispatch(_ header: WireHeader) {
        let found = objects.dispatch(id: header.sender) { key, methods in
            guard let methods, let signature = methods.signature(header.opcode, key.version) else {
                fail(
                    .wire(.unknownOpcode), object: 1, code: 1, message: "Invalid method"
                )
                return
            }
            do {
                let request = try input.take(signature)
                let count = request.rights.count
                defer { accounts.release(.rights, count) }
                methods.invoke(self, key, request)
            } catch let failure as WireFailure {
                fail(.wire(failure), object: 1, code: 1, message: "Invalid arguments")
            } catch { fail(.protocolError) }
        }
        if !found { fail(.invalidObject, object: 1, code: 0, message: "Unknown object") }
    }

    func enqueueBatch(_ body: @escaping () -> Bool) {
        guard end == nil else { return }
        guard let charge = WaylandCharge(accounts, .batches) else { fail(.capacity); return }
        batches.append { [charge] in withExtendedLifetime(charge, body) }
        wake()
    }

    private func receive(turn: inout WaylandScheduler.Turn) {
        var mayRead = turn.readBytes > 0
        while end == nil && !filePending && !turn.expired && (turn.requests > 0 || !batches.isEmpty)
        {
            turn.operations -= 1
            if let batch = batches.first {
                delivering = true
                let done = batch()
                delivering = false
                if done && !batches.isEmpty { batches.removeFirst() }
                if output.byteCount >= 16384 { return }
                continue
            }
            do {
                if let header = try input.peek() {
                    turn.requests -= 1
                    dispatch(header)
                    continue
                }
            } catch {
                fail(
                    .wire(error), code: error == .invalidSender ? 0 : 1,
                    message: "Invalid request header")
                return
            }
            // Do not truncate an otherwise admissible rights group just
            // because earlier work used part of this turn's allowance.
            // Unread kernel bytes keep `socketMayHoldInput` set.
            // Probe incomplete frames for immediate EOF, including a
            // half-close after the first bytes of a fragmented header.
            guard mayRead || input.byteCount > 0,
                turn.readBytes > 0, turn.rights == rightsPerTurn
            else { return }
            let previous = input.rightCount
            let result = input.read(
                descriptor, limit: turn.readBytes,
                credit: descriptors.credit(upTo: min(turn.rights, accounts.credit(.rights))))
            switch result {
            case .progress(let bytes):
                // A short stream read does not promise EOF. Process its
                // frames now. It took all there was, unless it ended at the
                // message whose rights it took.
                mayRead = bytes == min(turn.readBytes, WireHeader.maximumSize)
                let acquired = input.rightCount - previous
                socketMayHoldInput = mayRead || acquired > 0
                descriptors.acquired(acquired)
                guard accounts.reserve(.rights, acquired) else { fail(.capacity); return }
                turn.readBytes -= bytes
                turn.rights -= acquired
            case .blocked:
                socketMayHoldInput = false
                return
            case .interrupted: continue
            case .failed(let code): fail(.transport(code))
            case .eof:
                do { try input.finish(); fail(.peer) } catch { fail(.wire(error)) }
            }
        }
    }

    /// Registry fan-out is outbound work. Zero request credit lets its
    /// ordered batches run without taking input or calling a handler.
    func flushScheduled(turn: inout WaylandScheduler.Turn) {
        guard !active else { return }
        active = true
        defer { active = false }
        if !batches.isEmpty { receive(turn: &turn) }
        flush(turn: &turn)
    }

    private func flush(turn: inout WaylandScheduler.Turn) {
        let fd = descriptor
        while output.byteCount > 0 && !turn.expired && turn.writeBytes > 0 {
            let count = output.nextRightCount
            guard count <= turn.rights else { return }
            turn.operations -= 1
            switch output.write(
                limit: turn.writeBytes,
                using: { bytes, rights in
                    WaylandSocket.send(fd, bytes: bytes, rights: rights)
                })
            {
            case .progress(let sent):
                turn.writeBytes -= sent
                turn.rights -= count
                accounts.release(.rights, count)
            case .blocked: wantsWrite = true; return
            case .interrupted: continue
            case .failed(let code): fail(.transport(code)); return
            case .eof: fail(.peer); return
            }
        }
        if output.byteCount == 0 && outputReservation > 0 {
            output = WaylandOutputQueue()
            accounts.release(.output, outputReservation)
            outputReservation = 0
        }
    }

    func service(readable: Bool, writable: Bool, turn: inout WaylandScheduler.Turn)
        throws -> WaylandScheduler.Wait
    {
        active = true
        defer { active = false }
        if writable { wantsWrite = false }
        // While paused only hangup/error can produce a read notification.
        if filePending && readable { fail(.peer) }
        if readable { socketMayHoldInput = true }
        if end == nil && !wantsWrite { flush(turn: &turn) }
        if end == nil && (socketMayHoldInput || input.hasWork || !batches.isEmpty) {
            receive(turn: &turn)
        }
        if end == nil && !wantsWrite { flush(turn: &turn) }
        if end != nil {
            if output.byteCount > 0 {
                let fd = descriptor
                let before = output.rightCount
                _ = output.write(limit: 16384) { bytes, rights in
                    WaylandSocket.send(fd, bytes: bytes, rights: rights)
                }
                accounts.release(.rights, before - output.rightCount)
            }
            return .closed
        }
        if filePending {
            if !wantsWrite, output.byteCount > 0, let token {
                try scheduler?.schedule(token)
            }
            return .storage
        }
        if !batches.isEmpty || input.hasWork || socketMayHoldInput
            || (!wantsWrite && output.byteCount > 0)
        {
            return .runnable
        }
        return wantsWrite ? .output : .input
    }

    var onDisconnect: ((WaylandClientID) -> Void)?
    func close() {
        if let token { scheduler?.remove(token) }
    }
    func workers() -> ShmWorkers? { scheduler?.shmWorkers() }

    func removed() {
        guard token != nil else { return }
        token = nil
        if end == nil { end = .local }
        WaylandDiagnostics.disconnected(end ?? .local)
        socket = nil
        onDisconnect?(client)
        onDisconnect = nil
        batches = []
        accounts.release(.rights, input.rightCount + output.rightCount + delayedRights)
        delayedRights = 0
        input = WaylandInputQueue()
        output = WaylandOutputQueue()
        accounts.release(.output, outputReservation)
        outputReservation = 0
        accounts.release(.input, WireHeader.maximumSize * 2)
        accounts.release(.terminalBytes, Self.terminalBytes)
        if let scheduler {
            scheduler.retire(objects, accounts: accounts)
        } else {
            objects.disconnect()
            accounts.release(.connections)
        }
    }
}
