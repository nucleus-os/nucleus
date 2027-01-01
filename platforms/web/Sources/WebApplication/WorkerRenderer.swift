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
private struct Delivery: Sendable {
    let id: UInt64
    let generation: UInt64
    var result: Result<Void, any Error>
}
private let delivered = Lock<[Delivery]>([])

// A matching completion owns the publication credit. The worker has
// finished with both slots before the document calls a view's code.
@MainActor
func finishImages(_ ticket: UInt64, accepted: Bool) {
    if !accepted {
        pending.withLock { slot in
            if slot?.ticket == ticket { slot = nil }
        }
    }
    let results = delivered.withLock { slot in
        defer { slot = [] }
        return slot
    }
    guard accepted else { return }
    for item in results {
        guard let lent = externalImages.frames[item.id], lent.generation == item.generation else {
            continue
        }
        lent.frame.completed(item.result)
    }
}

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
        var owner: AnyObject?
        var generation: UInt64?
        var image: WebGPUImage?
    }

    let window = WindowRenderer()
    var producers: [UInt64: Producer] = [:]
    private var moving: Revision?
    private var nextEnd: UInt64?
    private var deliveries: [Delivery] = []

    private enum Preparation { case ready, validating, failed }

    private func prepareImages(_ frame: Revision) -> Preparation {
        producers = producers.filter { frame.images[$0.key]?.frame.factory === $0.value.factory }
        for (id, request) in frame.images {
            let factory = request.frame.factory
            var producer = producers[id] ?? Producer(factory: factory)
            guard producer.generation != request.generation else { continue }
            let result: Result<Void, any Error>
            do {
                let owner: AnyObject
                if let existing = producer.owner {
                    owner = existing
                } else {
                    guard let handle = webDevice() else { return .failed }
                    owner = try factory.create(OpaquePointer(handle))
                    producer.owner = owner
                }
                // Never bind a pipeline while the browser is still checking
                // its shader modules. Yield the worker turn before drawing.
                guard try factory.validated(owner) else {
                    producers[id] = producer
                    return .validating
                }
                producer.image = WebGPUImage(borrowing: try request.frame.draw(owner))
                result = .success(())
            } catch {
                // A refused producer leaves transparent pixels. Keep the
                // rest of the window drawable while the UI handles retry.
                guard let handle = webDevice() else { return .failed }
                producer.image = WebGPUImage(
                    .init(
                        width: Int32(request.frame.width), height: Int32(request.frame.height),
                        range: .standard), on: OpaquePointer(handle))
                result = .failure(error)
            }
            deliveries.append(Delivery(id: id, generation: request.generation, result: result))
            producer.generation = request.generation
            producers[id] = producer
        }
        return .ready
    }

    // Called after the queue fence. WebGPU reports drawing errors
    // asynchronously, on this worker's event loop.
    func finish() -> Bool {
        guard !deliveries.isEmpty else { return true }
        for index in deliveries.indices {
            guard case .success = deliveries[index].result,
                let producer = producers[deliveries[index].id], let owner = producer.owner
            else { continue }
            do {
                guard try producer.factory.validated(owner) else { return false }
            } catch {
                deliveries[index].result = .failure(error)
            }
        }
        delivered.withLock { $0 = deliveries }
        deliveries = []
        return true
    }

    // Each sample starts at the original publication. Integrating a delta
    // from the previous callback would accumulate drift on missed turns.
    // Only an adopted revision may change producers or borrow new images.
    func draw(_ incoming: Revision?, at time: UInt64) -> Int32 {
        guard let frame = incoming ?? moving else { return -1 }
        moving = nil
        if incoming != nil {
            switch prepareImages(frame) {
            case .ready: break
            case .failed: return WindowRenderer.Outcome.failed.rawValue
            case .validating:
                pending.withLock { $0 = frame }
                return 8
            }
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
    return renderer.draw(frame, at: UInt64(milliseconds * 1_000_000))
}

@c(finishRevision)
func finishRevision(_ handle: UnsafeMutableRawPointer) -> Bool {
    Unmanaged<WorkerRenderer>.fromOpaque(handle).takeUnretainedValue().finish()
}

@c(closeRenderer)
func closeRenderer(_ handle: UnsafeMutableRawPointer) {
    Unmanaged<WorkerRenderer>.fromOpaque(handle).release()
}
