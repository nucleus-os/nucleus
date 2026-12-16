// wp_color_representation_v1 on the router. The compositor imports RGB
// buffers whose color channels already carry premultiplied alpha, so it
// advertises the identity coefficients at full range and premultiplied
// electrical alpha. YCbCr coefficients, ranges, and chroma locations, and the
// other alpha modes, join the advertisement with the planar import of the GPU
// driver capability plan's Phase 5, which wraps each buffer with them.

import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

@MainActor
final class WpColorRepresentationManager {
    static let alphaModes: [WpColorRepresentationSurfaceV1AlphaMode] = [.premultipliedElectrical]
    static let coefficientsAndRanges:
        [(WpColorRepresentationSurfaceV1Coefficients, WpColorRepresentationSurfaceV1Range)] = [
            (.identity, .full)
        ]

    /// Advertise what the compositor imports to a freshly bound manager.
    func advertise(to handle: WaylandResourceHandle<WpColorRepresentationManagerV1Server>) {
        for mode in Self.alphaModes { handle.sendSupportedAlphaMode(alpha_mode: mode) }
        for (coefficients, range) in Self.coefficientsAndRanges {
            handle.sendSupportedCoefficientsAndRanges(coefficients: coefficients, range: range)
        }
        handle.sendDone()
    }
}

extension WpColorRepresentationManager: WpColorRepresentationManagerV1Requests {
    func getSurface(
        _ request: WaylandRequest<WpColorRepresentationManagerV1Server>,
        id: WlNewId<WpColorRepresentationSurfaceV1Server>,
        surface surfaceResource: WaylandBorrowedObject<WlSurfaceServer>
    ) {
        guard let surface = surfaceResource.owner(as: WlSurface.self) else { return }
        guard surface.claimAux(.colorRepresentation) else {
            request.postError(
                .surfaceExists, message: "wl_surface already has a color representation")
            return
        }
        guard
            id.create(
                owner: { handle in WpColorRepresentationSurface(resource: handle, surface: surface)
                },
                installed: { object in surface.addCommitObserver(object) }) != nil
        else {
            surface.releaseAux(.colorRepresentation)
            return
        }
    }
}

/// A surface's color representation: double-buffered, latched by
/// wl_surface.commit, which checks it against the committed contents.
@MainActor
final class WpColorRepresentationSurface: WlSurfaceCommitObserver {
    private let resource: WaylandResourceHandle<WpColorRepresentationSurfaceV1Server>
    private weak var surface: WlSurface?
    /// The chroma location the next commit latches, when one was set.
    private var pendingChromaLocation: WpColorRepresentationSurfaceV1ChromaLocation??
    private var chromaLocation: WpColorRepresentationSurfaceV1ChromaLocation?

    init(resource: WaylandResourceHandle<WpColorRepresentationSurfaceV1Server>, surface: WlSurface)
    {
        self.resource = resource
        self.surface = surface
    }

    isolated deinit {
        surface?.releaseAux(.colorRepresentation)
    }

    func captureSurfaceCommit(
        _ surface: WlSurface,
        bufferAttached: Bool,
        attachedBufferIsNonNull: Bool,
        attachedBufferSupportsExplicitSync: Bool,
        aux: inout SurfaceAuxState,
        effects: inout [() -> Void]
    ) -> Bool {
        let latched = pendingChromaLocation ?? chromaLocation
        pendingChromaLocation = nil
        let hasContents = bufferAttached ? attachedBufferIsNonNull : surface.hasCurrentBuffer
        // Every buffer the compositor imports is RGB, which has no
        // subsampled chroma to locate.
        if latched != nil, hasContents {
            resource.postError(
                .pixelFormat, message: "a chroma location requires a 4:2:0 YCbCr buffer")
            return false
        }
        chromaLocation = latched
        return true
    }

    private func requireSurface(
        _ request: WaylandRequest<WpColorRepresentationSurfaceV1Server>
    ) -> Bool {
        guard surface != nil else {
            request.postError(.inert, message: "the wl_surface was destroyed")
            return false
        }
        return true
    }
}

extension WpColorRepresentationSurface: WpColorRepresentationSurfaceV1Requests {
    func setAlphaMode(
        _ request: WaylandRequest<WpColorRepresentationSurfaceV1Server>,
        alpha_mode: WpColorRepresentationSurfaceV1AlphaMode
    ) {
        guard requireSurface(request) else { return }
        guard WpColorRepresentationManager.alphaModes.contains(alpha_mode) else {
            request.postError(
                .alphaMode, message: "alpha mode \(alpha_mode.rawValue) is not supported")
            return
        }
        // Premultiplied electrical alpha is how every buffer is read already.
    }

    func setCoefficientsAndRange(
        _ request: WaylandRequest<WpColorRepresentationSurfaceV1Server>,
        coefficients: WpColorRepresentationSurfaceV1Coefficients,
        range: WpColorRepresentationSurfaceV1Range
    ) {
        guard requireSurface(request) else { return }
        guard
            WpColorRepresentationManager.coefficientsAndRanges.contains(where: {
                $0.0 == coefficients && $0.1 == range
            })
        else {
            request.postError(
                .coefficients,
                message:
                    "coefficients \(coefficients.rawValue) at range \(range.rawValue) are not supported"
            )
            return
        }
        // The identity at full range is how every RGB buffer is read already.
    }

    func setChromaLocation(
        _ request: WaylandRequest<WpColorRepresentationSurfaceV1Server>,
        chroma_location: WpColorRepresentationSurfaceV1ChromaLocation
    ) {
        guard requireSurface(request) else { return }
        guard (1...6).contains(chroma_location.rawValue) else {
            request.postError(
                .chromaLocation, message: "chroma location \(chroma_location.rawValue) is invalid")
            return
        }
        pendingChromaLocation = .some(chroma_location)
    }
}
