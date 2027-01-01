import Glibc
package import BitmeadowUI
package import WindowClientRuntime
package import BitmeadowWindowClientWayland
package import WaylandClientDispatch
import WaylandProtocolTypes

/// An application's clipboard over the core `wl_data_device` selection.
///
/// This is the clipboard every Wayland application has, sandboxed or not: the
/// compositor offers the selection to the client while it has keyboard focus,
/// and accepts a new one only when the request quotes a serial from the user's
/// latest key, button, or touch press. Clipboard managers and the shell use
/// `ext-data-control` instead (``BitmeadowDesktopPasteboardAdapter``), which
/// reads the selection without focus and is withheld from confined clients.
///
/// The device takes no part in drag and drop: it destroys every offer that is
/// not the selection, so it can sit beside a drag-and-drop device on the same
/// seat.
@MainActor
@safe package final class BitmeadowDesktopSelectionAdapter: PasteboardAdapter {
    package typealias DiagnosticHandler =
        @MainActor @Sendable (_ operation: String, _ failure: PasteboardFailure) -> Void

    @MainActor
    @safe private final class Offer: WlDataOfferEvents {
        let proxy: WaylandProxy<WlDataOfferClient>
        private(set) var mimeTypes: Set<String> = []

        init(proxy: WaylandProxy<WlDataOfferClient>) throws {
            self.proxy = proxy
            try proxy.installListener(self)
        }

        var preferredMIMEType: String? {
            BitmeadowDesktopPasteboardAdapter.preferredPlainTextMIMEType(in: mimeTypes)
        }

        func offer(_ proxy: WaylandBorrowedProxy<WlDataOfferClient>, mime_type: String) {
            mimeTypes.insert(mime_type)
        }

        func sourceActions(
            _ proxy: WaylandBorrowedProxy<WlDataOfferClient>,
            source_actions: WlDataDeviceManagerDndAction
        ) {}

        func action(
            _ proxy: WaylandBorrowedProxy<WlDataOfferClient>,
            dnd_action: WlDataDeviceManagerDndAction
        ) {}
    }

    @MainActor
    @safe private final class Source: WlDataSourceEvents {
        let proxy: WaylandProxy<WlDataSourceClient>
        let payload: [UInt8]
        weak var adapter: BitmeadowDesktopSelectionAdapter?

        init(
            proxy: WaylandProxy<WlDataSourceClient>,
            payload: [UInt8],
            adapter: BitmeadowDesktopSelectionAdapter
        ) throws {
            self.proxy = proxy
            self.payload = payload
            self.adapter = adapter
            try proxy.installListener(self)
        }

        func target(_ proxy: WaylandBorrowedProxy<WlDataSourceClient>, mime_type: String?) {}

        func send(
            _ proxy: WaylandBorrowedProxy<WlDataSourceClient>,
            mime_type: String,
            fd: consuming WaylandClientOwnedFileDescriptor
        ) {
            let descriptor = fd.take()
            guard let adapter else {
                if descriptor >= 0 { _ = Glibc.close(descriptor) }
                return
            }
            adapter.source(self, send: mime_type, owning: descriptor)
        }

        func cancelled(_ proxy: WaylandBorrowedProxy<WlDataSourceClient>) {
            adapter?.sourceWasCancelled(self)
        }

        func dndDropPerformed(_ proxy: WaylandBorrowedProxy<WlDataSourceClient>) {}
        func dndFinished(_ proxy: WaylandBorrowedProxy<WlDataSourceClient>) {}
        func action(
            _ proxy: WaylandBorrowedProxy<WlDataSourceClient>,
            dnd_action: WlDataDeviceManagerDndAction
        ) {}
    }

    private let client: BitmeadowDesktopConnection
    private let seat: BitmeadowDesktopSeat
    private let manager: WaylandProxy<WlDataDeviceManagerClient>
    private var device: WaylandProxy<WlDataDeviceClient>?
    private let limits: BitmeadowDesktopTransferLimits
    private let diagnosticHandler: DiagnosticHandler
    private lazy var transferExecutor = DataTransferExecutor(
        pollSetDidChange: pollSetDidChange
    ) { [weak self] operation, failure in
        self?.diagnosticHandler(operation, Self.pasteboardFailure(from: failure))
    }
    private let pollSetDidChange: @MainActor () -> Void
    private var offers: [UInt: Offer] = [:]
    private var selectionOffer: Offer?
    private var sources: [UInt: Source] = [:]
    private var readRequestTokens: [UInt64: UInt64] = [:]
    private var readRequestSequence: UInt64 = 1
    private var isShutdown = false

    /// Nil when the compositor offers no `wl_data_device_manager` or the
    /// device cannot be created.
    package init?(
        client: BitmeadowDesktopConnection,
        seat: BitmeadowDesktopSeat,
        limits: BitmeadowDesktopTransferLimits = .init(),
        pollSetDidChange: @escaping @MainActor () -> Void,
        diagnosticHandler: @escaping DiagnosticHandler
    ) {
        guard let manager = client.dataDeviceManager,
            let device = try? manager.getDataDevice(seat: seat.protocolSeat)
        else { return nil }
        self.client = client
        self.seat = seat
        self.manager = manager
        self.device = device
        self.limits = limits
        self.pollSetDidChange = pollSetDidChange
        self.diagnosticHandler = diagnosticHandler
        do {
            try device.installListener(self)
        } catch {
            try? device.release()
            return nil
        }
    }

    isolated deinit {
        shutdown()
    }

    // MARK: Reactor

    package var pollDescriptors: [BitmeadowDesktopTransferPollDescriptor] {
        transferExecutor.pollDescriptors
    }

    package func nanosecondsUntilTransferDeadline(nowNanoseconds: UInt64) -> UInt64? {
        transferExecutor.nanosecondsUntilDeadline(nowNanoseconds: nowNanoseconds)
    }

    package func processPollResult(
        token: UInt64, result: BitmeadowWindowClientPollResult, nowNanoseconds: UInt64
    ) {
        transferExecutor.processPollResult(
            token: token, result: result, nowNanoseconds: nowNanoseconds)
    }

    package func expireTransfers(nowNanoseconds: UInt64) {
        transferExecutor.expireTransfers(nowNanoseconds: nowNanoseconds)
    }

    // MARK: PasteboardAdapter

    package func readString() async throws(PasteboardFailure) -> String? {
        if isShutdown { throw .unavailable }
        guard let offer = selectionOffer, let mime = offer.preferredMIMEType else {
            return nil
        }
        let requestID = readRequestSequence
        readRequestSequence &+= 1
        let result: Result<[UInt8], DataTransferFailure> =
            await withTaskCancellationHandler {
                if Task.isCancelled { return .failure(.cancelled) }
                return await withCheckedContinuation { continuation in
                    startRead(
                        requestID: requestID, offer: offer, mime: mime,
                        continuation: continuation)
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    guard let token = self?.readRequestTokens.removeValue(forKey: requestID)
                    else { return }
                    self?.transferExecutor.cancelRead(token: token)
                }
            }
        let bytes: [UInt8]
        do {
            bytes = try result.get()
        } catch let failure {
            throw Self.pasteboardFailure(from: failure)
        }
        guard let string = String(bytes: bytes, encoding: .utf8) else {
            throw .transport("selection payload was not valid UTF-8")
        }
        return string
    }

    package func writeString(_ string: String) async throws(PasteboardFailure) {
        let payload = Array(string.utf8)
        guard payload.count <= limits.maximumBytes else {
            throw .transport("selection exceeded \(limits.maximumBytes) byte limit")
        }
        guard !isShutdown, let device else { throw .unavailable }
        let serial = try authorizingSerial()
        let proxy: WaylandProxy<WlDataSourceClient>
        do {
            proxy = try manager.createDataSource()
        } catch {
            throw .transport("failed to create a Wayland data source")
        }
        let source: Source
        do {
            source = try Source(proxy: proxy, payload: payload, adapter: self)
        } catch {
            try? proxy.destroy()
            throw .transport("failed to listen to a Wayland data source")
        }
        do {
            for mime in BitmeadowDesktopPasteboardAdapter.preferredPlainTextMIMETypes {
                try proxy.offer(mime_type: mime)
            }
            try device.setSelection(source: proxy, serial: serial)
        } catch {
            source.adapter = nil
            try? proxy.destroy()
            throw .transport("failed to set the Wayland selection")
        }
        sources[proxy.identity] = source
        try checkTransport(operation: "write-selection")
    }

    package func clear() async throws(PasteboardFailure) {
        guard !isShutdown, let device else { throw .unavailable }
        let serial = try authorizingSerial()
        do {
            try device.setSelection(source: nil, serial: serial)
        } catch {
            throw .transport("failed to clear the Wayland selection")
        }
        try checkTransport(operation: "clear-selection")
    }

    package func shutdown() {
        guard !isShutdown else { return }
        isShutdown = true
        transferExecutor.shutdown()
        readRequestTokens.removeAll()
        selectionOffer = nil
        for offer in offers.values { try? offer.proxy.destroy() }
        offers.removeAll()
        for source in sources.values {
            source.adapter = nil
            try? source.proxy.destroy()
        }
        sources.removeAll()
        if let device {
            try? device.release()
            self.device = nil
        }
    }

    // MARK: Transfers

    /// The compositor accepts a selection only on the user's say: a press
    /// this client received. Without one there is nothing to quote.
    private func authorizingSerial() throws(PasteboardFailure) -> UInt32 {
        let serial = seat.latestInputSerial
        guard serial != 0 else {
            throw .transport("no key, button, or touch press authorizes the selection")
        }
        return serial
    }

    private func startRead(
        requestID: UInt64,
        offer: Offer,
        mime: String,
        continuation: CheckedContinuation<Result<[UInt8], DataTransferFailure>, Never>
    ) {
        var descriptors = [Int32](repeating: -1, count: 2)
        guard unsafe pipe2(&descriptors, O_CLOEXEC | O_NONBLOCK) == 0 else {
            continuation.resume(
                returning: .failure(
                    .transport(
                        "failed to create selection pipe: "
                            + (unsafe String(cString: strerror(errno))))))
            return
        }
        let readDescriptor = TransferFileDescriptor(owning: descriptors[0])
        let writeDescriptor = TransferFileDescriptor(owning: descriptors[1])
        do {
            try offer.proxy.receive(
                mime_type: mime,
                fd: WaylandClientOwnedFileDescriptor(writeDescriptor.release()))
        } catch {
            continuation.resume(
                returning: .failure(.transport("failed to request the Wayland selection")))
            return
        }
        let deadline = BitmeadowWindowClientMonotonicClock.nowNanoseconds()
            .saturatingAdd(limits.transferTimeoutNanoseconds)
        let token = transferExecutor.installRead(
            owning: readDescriptor,
            operation: "read-selection",
            byteLimit: limits.maximumBytes,
            deadlineNanoseconds: deadline
        ) { [weak self] result in
            self?.readRequestTokens.removeValue(forKey: requestID)
            continuation.resume(returning: result)
        }
        readRequestTokens[requestID] = token
        do {
            try checkTransport(operation: "read-selection")
        } catch let failure {
            transferExecutor.failRead(
                token: token, failure: .transport(String(describing: failure)))
        }
    }

    private func source(_ source: Source, send mime: String, owning fileDescriptor: Int32) {
        guard fileDescriptor >= 0 else { return }
        let statusFlags = fcntl(fileDescriptor, F_GETFL)
        guard statusFlags >= 0, fcntl(fileDescriptor, F_SETFL, statusFlags | O_NONBLOCK) == 0
        else {
            _ = Glibc.close(fileDescriptor)
            diagnosticHandler(
                "serve-selection",
                .transport(
                    "failed to configure selection descriptor: "
                        + (unsafe String(cString: strerror(errno)))))
            return
        }
        let descriptor = TransferFileDescriptor(owning: fileDescriptor)
        guard !isShutdown,
            BitmeadowDesktopPasteboardAdapter.preferredPlainTextMIMETypes.contains(mime)
        else { return }
        _ = transferExecutor.installWrite(
            owning: descriptor,
            operation: "serve-selection",
            payload: source.payload,
            deadlineNanoseconds: BitmeadowWindowClientMonotonicClock.nowNanoseconds()
                .saturatingAdd(limits.transferTimeoutNanoseconds))
    }

    private func sourceWasCancelled(_ source: Source) {
        guard sources.removeValue(forKey: source.proxy.identity) != nil else { return }
        source.adapter = nil
        try? source.proxy.destroy()
    }

    private func checkTransport(operation: String) throws(PasteboardFailure) {
        let result = client.transportError
        guard result != 0 else { return }
        throw .transport(
            "\(operation) transport failed: " + (unsafe String(cString: strerror(result))))
    }

    private nonisolated static func pasteboardFailure(
        from failure: DataTransferFailure
    ) -> PasteboardFailure {
        switch failure {
        case .cancelled: .cancelled
        case .transport(let message): .transport(message)
        }
    }

    private func destroy(_ offer: Offer) {
        offers.removeValue(forKey: offer.proxy.identity)
        try? offer.proxy.destroy()
    }
}

extension BitmeadowDesktopSelectionAdapter: WlDataDeviceEvents {
    package func dataOffer(
        _ proxy: WaylandBorrowedProxy<WlDataDeviceClient>,
        id: WaylandProxy<WlDataOfferClient>
    ) {
        do {
            offers[id.identity] = try Offer(proxy: id)
        } catch {
            try? id.destroy()
        }
    }

    /// A drag's offer is not the clipboard: release it at once.
    package func enter(
        _ proxy: WaylandBorrowedProxy<WlDataDeviceClient>,
        serial: UInt32,
        surface: WaylandBorrowedProxy<WlSurfaceClient>,
        x: Double,
        y: Double,
        id: WaylandBorrowedProxy<WlDataOfferClient>?
    ) {
        if let id, let offer = offers[id.identity] { destroy(offer) }
    }

    package func leave(_ proxy: WaylandBorrowedProxy<WlDataDeviceClient>) {}

    package func motion(
        _ proxy: WaylandBorrowedProxy<WlDataDeviceClient>, time: UInt32, x: Double, y: Double
    ) {}

    package func drop(_ proxy: WaylandBorrowedProxy<WlDataDeviceClient>) {}

    package func selection(
        _ proxy: WaylandBorrowedProxy<WlDataDeviceClient>,
        id: WaylandBorrowedProxy<WlDataOfferClient>?
    ) {
        let replacement: Offer?
        if let id {
            replacement = offers[id.identity]
        } else {
            replacement = nil
        }
        if let previous = selectionOffer, previous !== replacement { destroy(previous) }
        selectionOffer = replacement
    }
}
