import RenderModel
import Testing

@testable import FrameExecution

/// The generations of each decoded image, and which outputs redraw when one
/// changes. The renderer that holds the pixels asks nothing else.
@Suite struct ImageResidencyLedgerTests {
    private func source(_ name: String) -> ImageSource {
        ImageSource(path: name, maxWidth: 100, maxHeight: 100)
    }

    @Test func residencyInvalidatesOnlyConsumersWhenReady() {
        var ledger = ImageResidencyLedger()
        let registered = ledger.registerNew(handle: 7, source: source("wallpaper"))
        #expect(registered)
        ledger.consume(handle: 7, outputID: 10)
        ledger.consume(handle: 7, outputID: 30)
        _ = ledger.registerNew(handle: 8, source: source("badge"))
        ledger.consume(handle: 8, outputID: 20)
        #expect(ledger.consumers(of: [7, 7, 9]) == [10, 30])
        #expect(ledger.consumers(of: [7, 8]) == [10, 20, 30])

        let began = ledger.beginDecoding(handle: 7, generation: 1)
        #expect(began)
        let changed = ledger.finishReady(handle: 7, generation: 1)

        #expect(changed == [10, 30])
        #expect(ledger.outputRevision(10) > 0)
        #expect(ledger.outputRevision(20) == 0)
        #expect(ledger.outputRevision(30) == ledger.outputRevision(10))
    }

    @Test func retryAndReplacementAdvanceGenerationExplicitly() {
        var ledger = ImageResidencyLedger()
        let registered = ledger.registerNew(handle: 3, source: source("old"))
        #expect(registered)
        let began = ledger.beginDecoding(handle: 3, generation: 1)
        #expect(began)
        ledger.finishFailed(handle: 3, generation: 1, reason: .decodeFailure)

        let retryGeneration = ledger.retry(3)
        #expect(retryGeneration == 2)
        #expect(ledger.phase(for: 3) == .registered(generation: 2))
        let replacementGeneration = ledger.replace(3, with: source("new"))
        #expect(replacementGeneration == 3)
        #expect(ledger.source(for: 3) == source("new"))
        #expect(ledger.phase(for: 3) == .registered(generation: 3))
    }

    @Test func staleTerminalResultsCannotChangeCurrentGeneration() {
        var ledger = ImageResidencyLedger()
        let registered = ledger.registerNew(handle: 5, source: source("old"))
        #expect(registered)
        let beganOld = ledger.beginDecoding(handle: 5, generation: 1)
        #expect(beganOld)
        let replacementGeneration = ledger.replace(5, with: source("new"))
        #expect(replacementGeneration == 2)
        let beganNew = ledger.beginDecoding(handle: 5, generation: 2)
        #expect(beganNew)

        let staleReady = ledger.finishReady(handle: 5, generation: 1)
        let staleFailure = ledger.finishFailed(handle: 5, generation: 1, reason: .decodeFailure)
        #expect(staleReady.isEmpty)
        #expect(staleFailure.isEmpty)
        #expect(ledger.phase(for: 5) == .decoding(generation: 2))
    }

    @Test func dependencyIdentityIncludesGenerationState() {
        var ledger = ImageResidencyLedger()
        let registeredIcon = ledger.registerNew(handle: 3, source: source("icon"))
        let registeredPhoto = ledger.registerNew(handle: 9, source: source("photo"))
        #expect(registeredIcon)
        #expect(registeredPhoto)

        let both = ledger.dependencies(for: [3, 9])
        let iconOnly = ledger.dependencies(for: [3])
        #expect(both != iconOnly)
        #expect(both.versions.map(\.handle) == [3, 9])
    }

    @Test func returningToDecodingTargetsConsumersOfTheShownGeneration() {
        var ledger = ImageResidencyLedger()
        let registered = ledger.registerNew(handle: 4, source: source("wallpaper"))
        #expect(registered)
        ledger.consume(handle: 4, outputID: 2)
        let began = ledger.beginDecoding(handle: 4, generation: 1)
        #expect(began)
        ledger.finishReady(handle: 4, generation: 1)
        let before = ledger.outputRevision(2)
        let dependencies = ledger.dependencies(for: [4])

        let otherGeneration = ledger.returnToDecoding(handle: 4, generation: 2)
        #expect(otherGeneration.isEmpty)
        #expect(ledger.phase(for: 4) == .ready(generation: 1))
        let shown = ledger.returnToDecoding(handle: 4, generation: 1)
        #expect(shown == [2])
        #expect(ledger.phase(for: 4) == .decoding(generation: 1))
        #expect(ledger.outputRevision(2) > before)
        #expect(ledger.dependencies(for: [4]) != dependencies)

        // It is upload that is awaited, so the same generation is ready again.
        let readyAgain = ledger.finishReady(handle: 4, generation: 1)
        #expect(readyAgain == [2])
        #expect(ledger.phase(for: 4) == .ready(generation: 1))
    }

    @Test func evictionTargetsConsumersAndDropsState() {
        var ledger = ImageResidencyLedger()
        let registered = ledger.registerNew(handle: 4, source: source("wallpaper"))
        #expect(registered)
        ledger.consume(handle: 4, outputID: 2)
        let began = ledger.beginDecoding(handle: 4, generation: 1)
        #expect(began)
        ledger.finishReady(handle: 4, generation: 1)
        let before = ledger.outputRevision(2)

        let evicted = ledger.evict(4)
        #expect(evicted == [2])
        #expect(ledger.phase(for: 4) == nil)
        #expect(ledger.outputRevision(2) > before)
    }
}
