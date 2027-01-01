import BitmeadowUI
import WebImages

/// The latest frame supplied by each view, keyed by the window's surface ID.
@MainActor
final class WebExternalImages: WebImageService {
    struct Lent: Sendable {
        let frame: WebImageFrame
        /// Tells it from every other frame.
        let generation: UInt64
    }

    private(set) var frames: [UInt64: Lent] = [:]
    private var nextID: UInt64 = 1
    /// What the next frame is told from the others by.
    private(set) var nextGeneration: UInt64 = 1
    private var current: WebWindowDevice?
    private var observers: [@MainActor () -> Bool] = []

    var device: WebWindowDevice? {
        if current == nil { current = WebWindowDevice() }
        return current
    }

    func makeSurface() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    func releaseSurface(_ surfaceID: UInt64) {
        frames.removeValue(forKey: surfaceID)
    }

    func present(_ frame: WebImageFrame, on surfaceID: UInt64) {
        frames[surfaceID] = Lent(frame: frame, generation: nextGeneration)
        nextGeneration += 1
    }

    func whenDeviceIsLost(_ body: @escaping @MainActor () -> Bool) { observers.append(body) }

    /// Everything here belongs to the lost device. Views draw again once the
    /// page opens another.
    func deviceWasLost() {
        current = nil
        frames.removeAll()
        let notified = observers
        observers = []
        observers += notified.filter { $0() }
    }
}
