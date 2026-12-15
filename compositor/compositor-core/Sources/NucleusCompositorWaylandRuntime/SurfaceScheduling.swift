internal import NucleusCompositorServer

/// The surface queue can read output timing and request work. Only the
/// display owner advances the clock and changes the output configuration.
@MainActor
struct SurfaceOutput {
    private let display: Display
    init(_ display: Display) { self.display = display }

    var id: UInt64 { display.id }
    var logicalRect: LogicalRect { display.logicalRect }
    var pixelSize: PixelSize { display.pixelSize }
    var fractionalScale: Double { display.fractionalScale }
    var clock: PresentationClock { display.clock }

    func now() -> UInt64 { display.now() }
    func wake(atNanoseconds ns: UInt64) { display.wake(atNanoseconds: ns) }
    func requestRedraw(_ reasons: RedrawReasons) { display.requestRedraw(reasons) }
}

/// Queries used to admit a surface commit. The adapter can test whether
/// content answers a transaction, but cannot change the transaction.
@MainActor
struct SurfaceScheduling {
    private let server: NucleusCompositorServer
    let pointerCursorSurface: PointerCursorSurface
    private let transactions: WindowTransactions

    init(_ model: RouterModel) {
        pointerCursorSurface = model.pointerCursorSurface
        server = model.server
        transactions = model.transactions
    }

    var displays: [SurfaceOutput] { server.layout.displays.map { SurfaceOutput($0) } }
    func display(id: UInt64) -> SurfaceOutput? {
        server.layout.display(id: id).map { SurfaceOutput($0) }
    }
    func now() -> UInt64 { server.layout.now() }
    var nextDeadlineNs: UInt64? { transactions.nextDeadlineNs }

    func currentOutput(surfaceID: UInt32) -> UInt64? {
        server.windows.window(bySurfaceObjectId: surfaceID)?.currentOutputID
    }

    func placementOutput(surfaceID: UInt32) -> UInt64? {
        guard let window = server.windows.window(bySurfaceObjectId: surfaceID) else { return nil }
        return server.spaces.placementOutput(for: window, layout: server.layout, fullscreen: false)?
            .id
    }

    func owner(of surface: UInt32) -> (id: WindowID, source: WindowSource)? {
        guard let window = server.windows.window(bySurfaceObjectId: surface) else { return nil }
        return (window.id, window.source)
    }

    func surfaceID(for window: WindowID) -> UInt32? { server.window(id: window)?.surfaceObjectId }

    func answersWaitingEntry(_ window: WindowID, ackedSerial: UInt32?, x11Size: (UInt32, UInt32)?)
        -> Bool
    {
        transactions.answersWaitingEntry(window, ackedSerial: ackedSerial, x11Size: x11Size)
    }

    func appliesHeldAnswer(
        _ window: WindowID, ackedSerial: UInt32?, x11Size: (UInt32, UInt32)?,
        nowNs: UInt64, held: (WindowID) -> Bool
    ) -> Bool {
        transactions.appliesHeldAnswer(
            window, ackedSerial: ackedSerial, x11Size: x11Size,
            nowNs: nowNs, held: held)
    }

    func nextLatchNs(outputIDs: Set<UInt64>) -> UInt64 {
        let layout = server.layout
        let latches = layout.displays.filter { outputIDs.contains($0.id) }.map(\.nextLatchNs)
        if let earliest = latches.min() { return earliest }
        return layout.primaryDisplayID().flatMap { layout.display(id: $0) }?.nextLatchNs
            ?? layout.now()
    }

    func readinessDescriptor(acquire: RenderSyncPoint, deadlineNs: UInt64) -> Int32? {
        server.renderService?.readinessDescriptor(acquire: acquire, deadlineNs: deadlineNs)
    }

    func readinessDescriptor(dmabufPlane: Int32, deadlineNs: UInt64) -> Int32? {
        server.renderService?.readinessDescriptor(dmabufPlane: dmabufPlane, deadlineNs: deadlineNs)
    }
}
