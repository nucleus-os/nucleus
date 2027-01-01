import CompositionWebGPU
internal import FramePlanning
internal import NucleusSynchronization
internal import RenderModel
import SkiaGraphiteBridge
import WebImages

// One slot and one queue credit. The document publishes only after the
// previous fence returned. The worker removes the revision before drawing.
private struct Revision: Sendable {
    let ticket: UInt64
    let publication: ScenePublication
    let size: OutputTargetMetadata
    let owed: Bool
    let resources: SwiftResourceHost
    let images: [UInt64: WebExternalImages.Lent]
    let next: UInt64
    let nextEnd: UInt64?
}

private let pending = Lock<Revision?>(nil)

@MainActor
func publishWorkerFrame(
    _ publication: ScenePublication, ticket: UInt64, size: OutputTargetMetadata, isOwed: Bool,
    resources: SwiftResourceHost, images: WebExternalImages, nextEnd: UInt64?
) -> WindowRenderer.Outcome {
    let revision = Revision(
        ticket: ticket, publication: publication, size: size, owed: isOwed, resources: resources,
        images: images.frames, next: images.nextGeneration, nextEnd: nextEnd)
    guard
        pending.withLockIfAvailable({ slot in
            guard slot == nil else { return false }
            slot = revision
            return true
        }) == true
    else { return .failed }
    return .drawn
}

private final class WorkerRenderer {
    struct Producer {
        let factory: WebImageFactory
        let owner: AnyObject
        var generation: UInt64?
        var image: WebGPUImage?
    }

    let window = WindowRenderer()
    var producers: [UInt64: Producer] = [:]
    private var moving: Revision?
    private var nextEnd: UInt64?

    private func prepareImages(_ frame: Revision) throws -> Bool {
        producers = producers.filter { frame.images[$0.key]?.frame.factory === $0.value.factory }
        for (id, request) in frame.images {
            let factory = request.frame.factory
            if producers[id] == nil {
                guard let handle = webDevice() else { return false }
                let owner = try factory.create(OpaquePointer(handle))
                producers[id] = Producer(factory: factory, owner: owner)
            }
            guard var producer = producers[id], producer.generation != request.generation else {
                continue
            }
            producer.image = WebGPUImage(borrowing: try request.frame.draw(producer.owner))
            producer.generation = request.generation
            producers[id] = producer
        }
        return true
    }

    // Each sample starts at the original publication. Integrating a delta
    // from the previous callback would accumulate drift on missed turns.
    // Only an adopted revision may change producers or borrow new images.
    func draw(_ incoming: Revision?, at time: UInt64) throws -> Int32 {
        guard let frame = incoming ?? moving else { return -1 }
        moving = nil
        if incoming != nil {
            guard try prepareImages(frame) else { return WindowRenderer.Outcome.failed.rawValue }
            nextEnd = frame.nextEnd
        }
        let sample = frame.publication.sampled(at: time)
        let shown = sample ?? frame.publication
        let outcome = window.draw(
            frame.size, isOwed: incoming != nil && frame.owed, publication: shown,
            resources: frame.resources, generations: frame.images.mapValues(\.generation),
            next: frame.next, image: { self.producers[$0]?.image },
            adopting: incoming != nil, sampled: sample != nil)
        guard outcome.rawValue >= 0 else { return outcome.rawValue }
        // Bit zero means unchanged. Wake the publisher once at the first
        // end, even if another animation still needs worker callbacks.
        var status = outcome.rawValue
        if let end = nextEnd, time >= end || !shown.scene.isAnimating {
            nextEnd = nil
            status |= 4
        }
        if shown.scene.isAnimating {
            moving = frame
            status |= 2
        }
        return status
    }
}

// These opaque handles are local to the drawing pthread's JavaScript
// instance. Creation transfers one retain, and close consumes it once.
@c(openRenderer)
func openRenderer() -> UnsafeMutableRawPointer {
    Unmanaged.passRetained(WorkerRenderer()).toOpaque()
}

@c(drawRevision)
func drawRevision(_ handle: UnsafeMutableRawPointer, _ ticket: UInt64, _ milliseconds: Double)
    -> Int32
{
    guard milliseconds.isFinite, milliseconds >= 0 else { return -1 }
    var frame: Revision?
    if ticket != 0 {
        frame = pending.withLock { slot -> Revision? in
            guard slot?.ticket == ticket else { return nil }
            defer { slot = nil }
            return slot
        }
        guard frame != nil else { return -1 }
    }
    let renderer = Unmanaged<WorkerRenderer>.fromOpaque(handle).takeUnretainedValue()
    do {
        return try renderer.draw(frame, at: UInt64(milliseconds * 1_000_000))
    } catch {
        return WindowRenderer.Outcome.failed.rawValue
    }
}

@c(closeRenderer)
func closeRenderer(_ handle: UnsafeMutableRawPointer) {
    Unmanaged<WorkerRenderer>.fromOpaque(handle).release()
}
