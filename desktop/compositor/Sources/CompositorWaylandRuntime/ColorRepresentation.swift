// wp_color_representation_v1 on the router. A YCbCr buffer decodes with the
// coefficients, range and chroma location its client declares, and a
// translucent RGB buffer's colors are multiplied by alpha as it declares.

import BitmeadowGraphics
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

@MainActor
final class WpColorRepresentationManager {
    static let alphaModes: [WpColorRepresentationSurfaceV1AlphaMode] = [
        .premultipliedElectrical, .premultipliedOptical, .straight,
    ]
    static let coefficientsAndRanges:
        [(WpColorRepresentationSurfaceV1Coefficients, WpColorRepresentationSurfaceV1Range)] =
            [(.identity, .full)]
            + [WpColorRepresentationSurfaceV1Coefficients.bt601, .bt709, .bt2020].flatMap {
                [($0, .full), ($0, .limited)]
            }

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

extension YCbCrEncoding.Matrix {
    /// Nil for the identity, which RGB alone has.
    fileprivate init?(_ coefficients: WpColorRepresentationSurfaceV1Coefficients) {
        switch coefficients {
        case .bt601: self = .bt601
        case .bt709: self = .bt709
        case .bt2020: self = .bt2020
        default: return nil
        }
    }
}

/// A surface's color representation: double-buffered, latched by
/// wl_surface.commit, which checks it against the committed contents.
@MainActor
final class WpColorRepresentationSurface: WlSurfaceCommitObserver {
    private let resource: WaylandResourceHandle<WpColorRepresentationSurfaceV1Server>
    private weak var surface: WlSurface?
    // What the client last set, which the next commit latches.
    private var alpha = SurfaceAlpha.premultiplied
    private var coefficients: WpColorRepresentationSurfaceV1Coefficients?
    private var range: YCbCrEncoding.Range?
    private var chromaLocation: WpColorRepresentationSurfaceV1ChromaLocation?

    init(resource: WaylandResourceHandle<WpColorRepresentationSurfaceV1Server>, surface: WlSurface)
    {
        self.resource = resource
        self.surface = surface
    }

    isolated deinit {
        surface?.setPendingRepresentation(SurfaceRepresentation())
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
        guard let pixels = surface.committedPixels else { return true }
        if let coefficients, (YCbCrEncoding.Matrix(coefficients) != nil) != (pixels == .ycbcr) {
            resource.postError(
                .pixelFormat,
                message: "coefficients \(coefficients.rawValue) do not decode the buffer's format")
            return false
        }
        if chromaLocation != nil, pixels != .ycbcr {
            resource.postError(
                .pixelFormat, message: "a chroma location requires a 4:2:0 YCbCr buffer")
            return false
        }
        return true
    }

    /// Have the next commit latch what the client set, the rest as if it had
    /// set nothing.
    private func declare() {
        var encoding = YCbCrEncoding.undeclared
        if let coefficients, let range, let matrix = YCbCrEncoding.Matrix(coefficients) {
            encoding.matrix = matrix
            encoding.range = range
        }
        switch chromaLocation {
        // The renderer places no sample on the last of the pixels it covers,
        // as types 4 and 5 do down the image; halfway is the nearest it does.
        case .type0, .type4: (encoding.chromaX, encoding.chromaY) = (.cosited, .midpoint)
        case .type1, .type5: (encoding.chromaX, encoding.chromaY) = (.midpoint, .midpoint)
        case .type2: (encoding.chromaX, encoding.chromaY) = (.cosited, .cosited)
        case .type3: (encoding.chromaX, encoding.chromaY) = (.midpoint, .cosited)
        default: break
        }
        surface?.setPendingRepresentation(SurfaceRepresentation(encoding: encoding, alpha: alpha))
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
        switch alpha_mode {
        case .premultipliedElectrical: alpha = .premultiplied
        case .premultipliedOptical: alpha = .premultipliedLight
        case .straight: alpha = .straight
        default:
            request.postError(
                .alphaMode, message: "alpha mode \(alpha_mode.rawValue) is not supported")
            return
        }
        declare()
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
        self.coefficients = coefficients
        self.range = range == .full ? .full : .limited
        declare()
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
        chromaLocation = chroma_location
        declare()
    }
}
