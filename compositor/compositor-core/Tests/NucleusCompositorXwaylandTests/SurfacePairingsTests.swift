import Testing
@testable import NucleusCompositorXwayland

@Test func disconnectBeforeX11SerialCannotPairAReusedSurfaceID() {
    var pairs = SurfacePairings()
    let retired = SurfaceTicket(serial: 42, objectID: 7)
    #expect(pairs.register(retired) == nil)
    #expect(pairs.remove(retired) == nil)
    let window = XwaylandSurface(windowID: 5, overrideRedirect: false)
    #expect(pairs.register(window, serial: 42) == nil)
    let replacement = SurfaceTicket(serial: 43, objectID: 7)
    #expect(pairs.register(replacement) == nil)
    pairs.remove(window)
    #expect(pairs.register(window, serial: 43) === replacement)
    #expect(pairs.remove(retired) == nil)
    #expect(pairs.remove(replacement) === window)
    #expect(window.serial == nil)
}

@Test func lateWithdrawalCannotRetireAReplacementPair() {
    var pairs = SurfacePairings()
    let first = XwaylandSurface(windowID: 5, overrideRedirect: false)
    let second = XwaylandSurface(windowID: 5, overrideRedirect: false)
    let old = SurfaceTicket(serial: 42, objectID: 7)
    let current = SurfaceTicket(serial: 42, objectID: 7)
    #expect(pairs.register(first, serial: 42) == nil)
    #expect(pairs.register(old) === first)
    pairs.remove(first)
    #expect(pairs.register(current) == nil)
    #expect(pairs.register(second, serial: 42) === current)
    pairs.remove(first)
    #expect(pairs.remove(old) == nil)
    #expect(pairs.remove(current) === second)
}
