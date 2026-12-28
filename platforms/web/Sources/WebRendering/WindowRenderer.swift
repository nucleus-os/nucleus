import CompositionWebGPU
internal import FrameExecution
internal import FramePlanning
import Layers
internal import NucleusGraphics
import NucleusRendering
internal import RenderModel
import SkiaGraphiteBridge

/// Has the page's one window show its scene, drawn as every host draws. It
/// outlives the devices it draws with: what a frame shows and still lacks is
/// known without one.
@MainActor
final class WindowRenderer {
    /// What asking for a frame came to, as the page is told.
    enum Outcome: Int32 {
        case drawn = 0
        /// The canvas shows it already, and was not asked for a texture.
        case unchanged = 1
        /// Nothing was drawn. Connecting the canvas again can help.
        case retry = -4
        case failed = -5
    }

    /// What the frame of a turn is checked against. Nothing else runs during
    /// the turn, so none of it moves.
    private struct Held: HeldContent {
        let pictures: UInt64
        let lent: [UInt64: UInt64]
        let history: CompositionHistory

        func imageRevision(outputID: UInt64) -> UInt64 { pictures }

        func clientGenerations(
            _ clientSurfaceIDs: some Sequence<UInt64>
        ) -> [UInt64: UInt64?] {
            clientSurfaceIDs.reduce(into: [:]) { $0.updateValue(lent[$1], forKey: $1) }
        }

        /// The canvas shows the colors of sRGB alone.
        func contentRange(of draft: FrameDraft) -> ContentRange { .standard }

        func compositionHistory(outputID: UInt64) -> CompositionHistory { history }
    }

    private static let output: UInt64 = 1

    private let store: RetainedTreeStore
    private let lent: WebExternalImages
    private let admission = FrameAdmission()
    private var scene = CompiledScene()
    private var composer: WebFrameComposer?
    /// Advances with each change of a picture.
    private var pictures: UInt64 = 0
    private var serial: UInt64 = 0
    private var device: UInt64 = 0

    init(store: RetainedTreeStore, lent: WebExternalImages) {
        self.store = store
        self.lent = lent
        prepare()
    }

    /// Begin what the first frame would wait for, where the page has a device.
    private func prepare() {
        guard composer == nil, let handle = unsafe webDevice() else { return }
        composer = WebFrameComposer(device: unsafe OpaquePointer(handle))
        device += 1
        admission.contextChanged()
    }

    /// The page's device is gone, with every image made on it.
    func deviceWasLost() {
        composer = nil
        admission.contextChanged()
        admission.oweEveryOutput()
    }

    /// Whether the scene has room for another revision. Where it has none and
    /// none will be let go of, the one kept to compare with is.
    func hasRoom() -> Bool {
        if store.canPublish() { return true }
        if store.snapshotUsage.pending == 0 { scene = CompiledScene() }
        return false
    }

    /// Show the scene as it is now on a canvas of `size`. `isOwed` says that the
    /// canvas shows nothing any more, so that it needs a frame of whatever is
    /// there.
    func draw(_ size: OutputTargetMetadata, isOwed: Bool) -> Outcome {
        prepare()
        guard let composer else { return .retry }
        let target = RenderTargetAssembly.make(size)
        let known = admission.target(outputID: Self.output)
        if known?.pixelSize != target.pixelSize {
            admission.attach(outputID: Self.output, target: target)
        } else if known != target {
            admission.updateTarget(outputID: Self.output, target)
        } else if isOwed {
            admission.oweEveryOutput()
        }
        guard
            let publication = store.publishScene(
                rootContexts: [Self.output: [.init(raw: Layers.ContextID.root.rawValue)]])
        else { preconditionFailure("Another publisher consumed the browser frame credit") }
        let snapshot = publication.scene
        evict(admission.adopt(snapshot))
        scene.update(snapshot, paints: store.resourceHost.paintContents)
        if composer.update(from: store.resourceHost, of: scene) { pictures += 1 }
        let outcome = draw(publication, with: composer)
        if outcome.rawValue >= 0, admission.everyOutputShows(store.revision) {
            store.markPresented()
        }
        return outcome
    }

    private func draw(
        _ publication: ScenePublication, with composer: WebFrameComposer
    ) -> Outcome {
        let output = Self.output
        let held = Held(
            pictures: pictures, lent: lent.generations,
            history: composer.stores.history(of: output))
        let due: FrameAdmission.DueFrame
        switch admission.start(
            outputID: output, scene: publication.scene, imageRevision: pictures,
            isReady: { true }, wantsFrame: { false })
        {
        case .none(.unchanged): return .unchanged
        case .none: return .failed
        case .due(let frame): due = frame
        }
        let claim = admission.claim(outputID: output, due, of: publication, holding: held) {
            .init(
                scene: scene.view, resourceHost: store.resourceHost,
                nextContentGeneration: lent.nextGeneration, copies: [],
                cursor: CursorComposition(), scansOut: false)
        }
        guard let claim else { return .failed }
        // Whatever ends the frame before it is offered leaves its damage.
        defer { if admission.holds(claim) { evict(admission.release(outputID: output)) } }
        guard
            let frame = admission.finish(
                claim.draft(), of: claim, holding: held, displayConverts: { _ in false },
                targetHolds: { _ in false })
        else { return .failed }
        if !claim.isForced, frame.drawsNothingNew {
            composer.stores.adoptUnchanged(frame)
            evict(admission.settleUnchanged(outputID: output))
            return .unchanged
        }
        serial += 1
        do throws(WebFrameComposer.Failure) {
            try composer.render(frame, as: serial, lent: { lent.image($0) }) {
                unsafe acquireCanvasTexture().map {
                    WebGPUImage(adopting: unsafe OpaquePointer($0))
                }
            }
        } catch {
            switch error {
            case .exhausted:
                composer.relieveMemory()
                return .retry
            case .outdated: return .retry
            case .failed(let reason):
                print("Frame failed:", reason)
                return .failed
            }
        }
        // The page's queue has the frame, and the canvas shows it.
        let submission = SubmissionIdentity(context: device, serial: serial)
        admission.noteSubmission(outputID: output, as: submission)
        let offer = FrameOffer(
            outputID: output, serial: serial, revision: frame.generations.scene)
        evict(admission.present(offer, composed: nil, cover: nil))
        _ = admission.settle(offer, as: .accepted)
        composer.stores.accept(output)
        return .drawn
    }

    /// Let go of what is kept to draw `layers`, which the scene dropped.
    private func evict(_ layers: Set<UInt64>) {
        for layer in layers { composer?.stores.releasePaintings(ofLayer: layer) }
    }
}
