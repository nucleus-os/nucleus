import Dispatch
import Glibc
import Testing

@testable import WindowClientRender

@Test @MainActor
func bufferReleaseWakesTheHostWhileTheMainActorIsOccupied() throws {
    // pipe writes two descriptors. The watch takes ownership of the read end.
    var descriptors: [Int32] = [-1, -1]
    try #require(unsafe pipe(&descriptors) == 0)
    let wake = DispatchSemaphore(value: 0)
    let source = WaylandBufferPresenter.watchRelease(descriptor: descriptors[0]) {
        wake.signal()
    }
    defer { source.cancel() }
    close(descriptors[1])
    #expect(wake.wait(timeout: .now() + 2) == .success)
    #expect(source.isCancelled)
}
