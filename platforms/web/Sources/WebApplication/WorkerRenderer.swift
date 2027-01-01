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
}

private let pending = Lock<Revision?>(nil)

@MainActor
func publishWorkerFrame(
    _ publication: ScenePublication, ticket: UInt64, size: OutputTargetMetadata, isOwed: Bool,
    resources: SwiftResourceHost, images: WebExternalImages
) -> WindowRenderer.Outcome {
    let revision = Revision(
        ticket: ticket, publication: publication, size: size, owed: isOwed, resources: resources,
        images: images.frames, next: images.nextGeneration)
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

    func draw(_ frame: Revision) throws -> WindowRenderer.Outcome {
        producers = producers.filter { frame.images[$0.key]?.frame.factory === $0.value.factory }
        for (id, request) in frame.images {
            let factory = request.frame.factory
            if producers[id] == nil {
                guard let handle = webDevice() else { return .failed }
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
        return window.draw(
            frame.size, isOwed: frame.owed, publication: frame.publication,
            resources: frame.resources, generations: frame.images.mapValues(\.generation),
            next: frame.next, image: { self.producers[$0]?.image })
    }
}

// These opaque handles are local to the drawing pthread's JavaScript
// instance. Creation transfers one retain, and close consumes it once.
@c(openRenderer)
func openRenderer() -> UnsafeMutableRawPointer {
    Unmanaged.passRetained(WorkerRenderer()).toOpaque()
}

@c(drawRevision)
func drawRevision(_ handle: UnsafeMutableRawPointer, _ ticket: UInt64) -> Int32 {
    guard
        let frame = pending.withLock({ slot -> Revision? in
            guard slot?.ticket == ticket else { return nil }
            defer { slot = nil }
            return slot
        })
    else { return -1 }
    let renderer = Unmanaged<WorkerRenderer>.fromOpaque(handle).takeUnretainedValue()
    do {
        return try renderer.draw(frame).rawValue
    } catch {
        return WindowRenderer.Outcome.failed.rawValue
    }
}

@c(closeRenderer)
func closeRenderer(_ handle: UnsafeMutableRawPointer) {
    Unmanaged<WorkerRenderer>.fromOpaque(handle).release()
}
