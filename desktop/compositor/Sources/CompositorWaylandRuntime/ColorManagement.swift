import BitmeadowGraphics
// wp_color_manager_v1 on the router. Clients describe their content with
// immutable image descriptions, parametric or ICC, and learn each output's and
// each surface's preferred description. A surface's description is ordinary
// double-buffered state: set_image_description updates pending state and
// wl_surface.commit latches it with the buffer it describes. The renderer reads
// each buffer in its surface's space; the compositor composes in extended sRGB,
// whose linear one is every description's reference white.

import Glibc
internal import Tracy
import CompositorServer
import LinuxPrimitives
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

// MARK: - Image description records

/// One immutable image description: what a `wp_image_description_v1` refers
/// to. Protocol objects created from the same description share a record and
/// its identity, which is never reused.
@MainActor
final class ImageDescriptionRecord {
    private static var nextIdentity: UInt64 = 1

    let identity: UInt64
    /// What the renderer reads a buffer in this description with, and how
    /// bright the description says it gets.
    let color: SurfaceColor
    /// What `get_information` reports; nil when the request that made the
    /// description does not allow it.
    let information: ImageDescriptionInformation?

    init(
        space: SurfaceColorSpace, peak: Double? = nil, information: ImageDescriptionInformation?
    ) {
        identity = Self.nextIdentity
        Self.nextIdentity &+= 1
        color = SurfaceColor(space: space, peak: peak.map(Float.init))
        self.information = information
    }

    /// The description of an output whose characterization is unknown.
    static let sRGBOutput = ImageDescriptionRecord(
        output: .sRGBDefault, parametric: true)

    /// `color`'s description: its ICC profile when one characterizes it and
    /// `parametric` is false, else its primaries and transfer function.
    convenience init(output color: OutputColorState, parametric: Bool) {
        if !parametric, let profile = color.iccProfile {
            self.init(space: .icc(profile), information: .icc(profile))
            return
        }
        let information = ImageDescriptionInformation.Parametric(output: color)
        self.init(
            space: parametric ? information.space : color.encoding,
            peak: information.targetLuminance.maximum / information.luminances.reference,
            information: .parametric(information))
    }

    /// Send `ready` or `ready2`, as the object's version has it.
    func sendReady(to handle: WaylandResourceHandle<WpImageDescriptionV1Server>) {
        if handle.supportsReady2 {
            handle.sendReady2(
                identity_hi: UInt32(truncatingIfNeeded: identity >> 32),
                identity_lo: UInt32(truncatingIfNeeded: identity))
        } else {
            handle.sendReady(identity: UInt32(truncatingIfNeeded: identity))
        }
    }
}

/// The information events of a description that allows `get_information`.
enum ImageDescriptionInformation {
    case icc([UInt8])
    case parametric(Parametric)

    /// A parametric description as the protocol carries it.
    struct Parametric {
        var primaries: DisplayPrimaries
        var transfer: ColorManagementTransfer
        /// cd/m²: minimum, maximum, reference white.
        var luminances: (minimum: Double, maximum: Double, reference: Double)
        var targetPrimaries: DisplayPrimaries
        /// cd/m²: minimum, maximum.
        var targetLuminance: (minimum: Double, maximum: Double)
        var maxCLL: UInt32?
        var maxFALL: UInt32?

        /// What the renderer reads a buffer in this description with: its
        /// transfer function, scaled so the reference white decodes to one.
        var space: SurfaceColorSpace {
            .parametric(
                primaries: primaries,
                transfer: transfer.surfaceTransfer(
                    maximum: luminances.maximum, reference: luminances.reference))
        }

        /// An output's description. The final pass maps the working space's
        /// one to an SDR output's signal one, so an SDR output's maximum is
        /// its reference white.
        init(output color: OutputColorState) {
            let luminance = color.luminance
            primaries = color.primaries
            // An HDR10 output's signal is BT.2020; the display it shows on
            // is its own gamut and luminance.
            targetPrimaries = color.hdr?.masteringPrimaries ?? color.primaries
            maxCLL = color.hdr.map { UInt32($0.maximumLuminance.rounded()) }
            maxFALL = color.hdr.map { UInt32($0.maximumFrameAverageLuminance.rounded()) }
            switch color.transfer {
            case .perceptualQuantizer:
                transfer = .named(.st2084Pq)
                luminances = (
                    luminance.minimum, luminance.minimum + 10000, luminance.referenceWhite
                )
                targetLuminance = (luminance.minimum, luminance.maximum)
            case .hybridLogGamma:
                transfer = .named(.hlg)
                luminances = (luminance.minimum, 1000, luminance.referenceWhite)
                targetLuminance = (luminance.minimum, luminance.maximum)
            case .gamma(let exponent):
                transfer = .power(exponent)
                luminances = (luminance.minimum, luminance.referenceWhite, luminance.referenceWhite)
                targetLuminance = (luminance.minimum, luminance.referenceWhite)
            case .sRGB, .toneCurves:
                // Tone curves are a profile's, which the parametric form
                // approximates with the sRGB curve.
                transfer = .named(.compoundPower24)
                luminances = (luminance.minimum, luminance.referenceWhite, luminance.referenceWhite)
                targetLuminance = (luminance.minimum, luminance.referenceWhite)
            }
        }

        init(
            primaries: DisplayPrimaries, transfer: ColorManagementTransfer,
            luminances: (minimum: Double, maximum: Double, reference: Double),
            targetPrimaries: DisplayPrimaries, targetLuminance: (minimum: Double, maximum: Double),
            maxCLL: UInt32?, maxFALL: UInt32?
        ) {
            self.primaries = primaries
            self.transfer = transfer
            self.luminances = luminances
            self.targetPrimaries = targetPrimaries
            self.targetLuminance = targetLuminance
            self.maxCLL = maxCLL
            self.maxFALL = maxFALL
        }
    }
}

/// A parametric description's transfer function as the protocol names it.
enum ColorManagementTransfer: Equatable {
    case named(WpColorManagerV1TransferFunction)
    /// A power law with this exponent.
    case power(Double)

    /// The cd/m² a named function implies for the primary color volume's
    /// minimum, maximum, and reference white.
    var defaultLuminances: (minimum: Double, maximum: Double, reference: Double) {
        switch self {
        case .named(.bt1886): (0.01, 100, 100)
        case .named(.st2084Pq): (0.005, 10000, 203)
        case .named(.hlg): (0.005, 1000, 203)
        default: (0.2, 80, 80)
        }
    }

    /// How values decode to linear light with the reference white at one,
    /// for a primary color volume of `maximum` and `reference` cd/m². The
    /// minimum luminance is not applied: black stays black. Nil for a
    /// function the renderer cannot decode.
    func surfaceTransfer(maximum: Double, reference: Double) -> SurfaceTransfer {
        let scale = Float(maximum / reference)
        switch self {
        case .named(.st2084Pq):
            return .perceptualQuantizer(referenceWhite: Float(reference))
        case .named(.hlg):
            // ITU-R BT.2100's system gamma for a display of this peak.
            let gamma = max(1, 1.2 + 0.42 * log10(maximum / 1000))
            return .hybridLogGamma(
                referenceWhite: Float(reference), peak: Float(maximum), systemGamma: Float(gamma))
        case .power(let exponent):
            return .curve(ParametricCurve.power(Float(exponent)).scaled(by: scale))
        case .named(let name):
            return .curve((Self.curves[name] ?? .sRGB).scaled(by: scale))
        }
    }

    /// The named functions a parametric curve represents.
    static let curves: [WpColorManagerV1TransferFunction: ParametricCurve] = [
        .bt1886: .power(2.4),
        .gamma22: .power(2.2),
        .gamma28: .power(2.8),
        .st240: .inverseCameraCurve(alpha: 1.1115, power: 0.45, slope: 4, beta: 0.0228),
        .extLinear: .linear,
        .xvycc: .inverseCameraCurve(alpha: 1.099, power: 0.45, slope: 4.5, beta: 0.018),
        .srgb: .sRGB,
        .extSrgb: .sRGB,
        .compoundPower24: .sRGB,
        .st428: ParametricCurve(g: 2.6, a: Float(pow(52.37 / 48, 1 / 2.6))),
    ]
}

/// The named sets of primaries the compositor converts from. CIE 1931 XYZ is
/// not one: its blue primary has no luminance, so no RGB matrix holds it.
let colorManagementPrimaries: [WpColorManagerV1Primaries: DisplayPrimaries] = {
    func primaries(
        _ r: (Double, Double), _ g: (Double, Double), _ b: (Double, Double),
        _ w: (Double, Double)
    ) -> DisplayPrimaries {
        DisplayPrimaries(
            red: Chromaticity(x: r.0, y: r.1), green: Chromaticity(x: g.0, y: g.1),
            blue: Chromaticity(x: b.0, y: b.1), white: Chromaticity(x: w.0, y: w.1))
    }
    let d65 = (0.3127, 0.3290)
    let illuminantC = (0.310, 0.316)
    return [
        .srgb: .sRGB,
        .palM: primaries((0.67, 0.33), (0.21, 0.71), (0.14, 0.08), illuminantC),
        .pal: primaries((0.64, 0.33), (0.29, 0.60), (0.15, 0.06), d65),
        .ntsc: primaries((0.630, 0.340), (0.310, 0.595), (0.155, 0.070), d65),
        .genericFilm: primaries((0.681, 0.319), (0.243, 0.692), (0.145, 0.049), illuminantC),
        .bt2020: .bt2020,
        .dciP3: primaries((0.680, 0.320), (0.265, 0.690), (0.150, 0.060), (0.314, 0.351)),
        .displayP3: .displayP3,
        .adobeRgb: primaries((0.64, 0.33), (0.21, 0.71), (0.15, 0.06), d65),
    ]
}()

// MARK: - Manager

/// The rendering intents the compositor applies. It converts colorimetrically
/// relative to white and clips out-of-gamut colors keeping their hue, which
/// serves perceptual requests too.
private let supportedIntents: [WpColorManagerV1RenderIntent] = [.perceptual, .relative]

/// The named transfer functions a client of `version` may use: those not
/// deprecated in it, which the compositor decodes.
func supportedTransferFunctions(version: Int32) -> [WpColorManagerV1TransferFunction] {
    var names: [WpColorManagerV1TransferFunction] = [
        .bt1886, .gamma22, .gamma28, .st240, .extLinear, .xvycc, .st2084Pq, .st428, .hlg,
    ]
    names += version >= 2 ? [.compoundPower24] : [.srgb, .extSrgb]
    return names
}

@MainActor
final class WpColorManager {
    typealias PrepareSpace = @Sendable (SurfaceColorSpace) -> SurfaceColorSpace?
    private let prepareSpace: () -> PrepareSpace

    init(prepareSpace: @escaping () -> PrepareSpace) { self.prepareSpace = prepareSpace }

    /// Advertise what the compositor supports to a freshly bound manager.
    func advertise(to handle: WaylandResourceHandle<WpColorManagerV1Server>) {
        let version = handle.version ?? 1
        for intent in supportedIntents { handle.sendSupportedIntent(render_intent: intent) }
        var features: [WpColorManagerV1Feature] = [
            .iccV2V4, .parametric, .setPrimaries, .setTfPower, .setLuminances,
            .setMasteringDisplayPrimaries, .extendedTargetVolume, .windowsScrgb,
        ]
        if version >= 3 { features.append(.windowsBt2100) }
        for feature in features { handle.sendSupportedFeature(feature: feature) }
        for name in supportedTransferFunctions(version: version) {
            handle.sendSupportedTfNamed(tf: name)
        }
        for name in colorManagementPrimaries.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            handle.sendSupportedPrimariesNamed(primaries: name)
        }
        handle.sendDone()
    }
}

extension WpColorManager: WpColorManagerV1Requests {
    func getOutput(
        _ request: WaylandRequest<WpColorManagerV1Server>,
        id: WlNewId<WpColorManagementOutputV1Server>,
        output outputResource: WaylandBorrowedObject<WlOutputServer>
    ) {
        let output = outputResource.output
        id.create(
            owner: { handle in WpColorManagementOutput(resource: handle, output: output) },
            installed: { object in output?.registerColorOutput(object) })
    }

    func getSurface(
        _ request: WaylandRequest<WpColorManagerV1Server>,
        id: WlNewId<WpColorManagementSurfaceV1Server>,
        surface surfaceResource: WaylandBorrowedObject<WlSurfaceServer>
    ) {
        guard let surface = surfaceResource.owner(as: WlSurface.self) else { return }
        guard surface.claimAux(.colorManagement) else {
            request.postError(
                .surfaceExists, message: "wl_surface already has a color management surface")
            return
        }
        guard
            id.create(owner: { handle in
                WpColorManagementSurface(resource: handle, surface: surface)
            }) != nil
        else {
            surface.releaseAux(.colorManagement)
            return
        }
    }

    func getSurfaceFeedback(
        _ request: WaylandRequest<WpColorManagerV1Server>,
        id: WlNewId<WpColorManagementSurfaceFeedbackV1Server>,
        surface surfaceResource: WaylandBorrowedObject<WlSurfaceServer>
    ) {
        guard let surface = surfaceResource.owner(as: WlSurface.self) else { return }
        id.create(
            owner: { handle in
                WpColorManagementSurfaceFeedback(resource: handle, surface: surface)
            },
            installed: { feedback in surface.registerColorFeedback(feedback) })
    }

    func createIccCreator(
        _ request: WaylandRequest<WpColorManagerV1Server>,
        obj: WlNewId<WpImageDescriptionCreatorIccV1Server>
    ) {
        obj.create(owner: { _ in WpImageDescriptionCreatorIcc(prepareSpace: self.prepareSpace()) })
    }

    func createParametricCreator(
        _ request: WaylandRequest<WpColorManagerV1Server>,
        obj: WlNewId<WpImageDescriptionCreatorParamsV1Server>
    ) {
        let version = request.version
        obj.create(owner: { _ in
            WpImageDescriptionCreatorParams(version: version, prepareSpace: self.prepareSpace())
        })
    }

    func createWindowsScrgb(
        _ request: WaylandRequest<WpColorManagerV1Server>,
        image_description: WlNewId<WpImageDescriptionV1Server>
    ) {
        // Extended linear BT.709 whose one is 80 cd/m², read with the
        // BT.2408 reference white of 203 cd/m².
        WpImageDescription.create(
            image_description,
            record: ImageDescriptionRecord(
                space: .parametric(
                    primaries: .sRGB, transfer: .curve(ParametricCurve.linear.scaled(by: 80 / 203))),
                information: nil))
    }

    func getImageDescription(
        _ request: WaylandRequest<WpColorManagerV1Server>,
        image_description: WlNewId<WpImageDescriptionV1Server>,
        reference: WaylandBorrowedObject<WpImageDescriptionReferenceV1Server>
    ) {
        // The compositor implements no protocol that makes references.
        WpImageDescription.create(
            image_description, failure: (.unsupported, "the reference names no image description"))
    }

    func createWindowsBt2100(
        _ request: WaylandRequest<WpColorManagerV1Server>,
        image_description: WlNewId<WpImageDescriptionV1Server>
    ) {
        WpImageDescription.create(
            image_description,
            record: ImageDescriptionRecord(
                space: .parametric(
                    primaries: .bt2020, transfer: .perceptualQuantizer(referenceWhite: 203)),
                information: nil))
    }
}

// MARK: - Image descriptions

@MainActor
final class WpImageDescription {
    /// The description, or nil for one that failed and never becomes ready.
    let record: ImageDescriptionRecord?

    private init(record: ImageDescriptionRecord?) {
        self.record = record
    }

    /// Make `id` a ready description of `record`.
    static func create(
        _ id: WlNewId<WpImageDescriptionV1Server>, record: ImageDescriptionRecord
    ) {
        var handle: WaylandResourceHandle<WpImageDescriptionV1Server>?
        id.create(owner: { resource in
            handle = resource
            return WpImageDescription(record: record)
        })
        if let handle { record.sendReady(to: handle) }
    }

    /// Make `id` a description that failed for `failure`.
    static func create(
        _ id: WlNewId<WpImageDescriptionV1Server>,
        failure: (cause: WpImageDescriptionV1Cause, message: String)
    ) {
        var handle: WaylandResourceHandle<WpImageDescriptionV1Server>?
        id.create(
            owner: { resource in
                handle = resource
                return WpImageDescription(record: nil)
            })
        handle?.sendFailed(cause: failure.cause, msg: failure.message)
    }
}

extension WpImageDescription: WpImageDescriptionV1Requests {
    func getInformation(
        _ request: WaylandRequest<WpImageDescriptionV1Server>,
        information: WlNewId<WpImageDescriptionInfoV1Server>
    ) {
        guard let record else {
            request.postError(.notReady, message: "the image description is not ready")
            return
        }
        guard let details = record.information else {
            request.postError(
                .noInformation, message: "this image description does not allow get_information")
            return
        }
        var handle: WaylandResourceHandle<WpImageDescriptionInfoV1Server>?
        information.create(owner: { resource in
            handle = resource
            return ImageDescriptionInfo()
        })
        guard let handle else { return }
        ImageDescriptionInfo.send(details, to: handle)
        handle.sendDone()
        handle.destroy()
    }
}

/// Owner of a `wp_image_description_info_v1`, which lives only until its
/// `done` event.
@MainActor
final class ImageDescriptionInfo {
    static func send(
        _ information: ImageDescriptionInformation,
        to handle: WaylandResourceHandle<WpImageDescriptionInfoV1Server>
    ) {
        switch information {
        case .icc(let profile):
            guard let file = try? LinuxSealedFile(name: "bitmeadow-icc-profile", bytes: profile)
            else { return }
            file.withBorrowedDescriptor { descriptor in
                _ = handle.sendIccFile(icc: descriptor.rawValue, icc_size: UInt32(profile.count))
            }
        case .parametric(let description):
            let p = Self.wire(description.primaries)
            handle.sendPrimaries(
                r_x: p[0], r_y: p[1], g_x: p[2], g_y: p[3], b_x: p[4], b_y: p[5], w_x: p[6],
                w_y: p[7])
            if let name = colorManagementPrimaries.first(where: {
                $0.value == description.primaries
            })?.key {
                handle.sendPrimariesNamed(primaries: name)
            }
            switch description.transfer {
            case .named(let name): handle.sendTfNamed(tf: name)
            case .power(let exponent):
                handle.sendTfPower(eexp: UInt32((exponent * 10000).rounded()))
            }
            let l = description.luminances
            handle.sendLuminances(
                min_lum: UInt32((l.minimum * 10000).rounded()),
                max_lum: UInt32(l.maximum.rounded()),
                reference_lum: UInt32(l.reference.rounded()))
            let t = Self.wire(description.targetPrimaries)
            handle.sendTargetPrimaries(
                r_x: t[0], r_y: t[1], g_x: t[2], g_y: t[3], b_x: t[4], b_y: t[5], w_x: t[6],
                w_y: t[7])
            handle.sendTargetLuminance(
                min_lum: UInt32((description.targetLuminance.minimum * 10000).rounded()),
                max_lum: UInt32(description.targetLuminance.maximum.rounded()))
            if let maxCLL = description.maxCLL { handle.sendTargetMaxCll(max_cll: maxCLL) }
            if let maxFALL = description.maxFALL { handle.sendTargetMaxFall(max_fall: maxFALL) }
        }
    }

    /// Chromaticities as the protocol carries them: times a million.
    private static func wire(_ primaries: DisplayPrimaries) -> [Int32] {
        [
            primaries.red.x, primaries.red.y, primaries.green.x, primaries.green.y,
            primaries.blue.x, primaries.blue.y, primaries.white.x, primaries.white.y,
        ].map { Int32(($0 * 1_000_000).rounded()) }
    }
}

// MARK: - ICC creator

@MainActor
final class WpImageDescriptionCreatorIcc {
    private let prepareSpace: WpColorManager.PrepareSpace

    init(prepareSpace: @escaping WpColorManager.PrepareSpace) { self.prepareSpace = prepareSpace }

    /// The largest profile the protocol allows.
    static let maximumSize = 32 * 1024 * 1024

    private enum Outcome: Sendable {
        case badFd, outOfFile, failed, unsupported, ready(SurfaceColorSpace)
    }
    private var result: Outcome?

    /// The profile's bytes, or why they cannot describe a buffer.
    private nonisolated static func validate(
        _ profile: [UInt8], prepareSpace: WpColorManager.PrepareSpace
    ) -> SurfaceColorSpace? {
        // ICC.1 header: major version at 8, class at 12, data color space at 16.
        guard profile.count >= 128, profile[8] == 2 || profile[8] == 4 else { return nil }
        let deviceClass = Array(profile[12..<16])
        let colorSpace = Array(profile[16..<20])
        guard deviceClass == Array("mntr".utf8) || deviceClass == Array("spac".utf8),
            colorSpace == Array("RGB ".utf8)
        else { return nil }
        let space = SurfaceColorSpace.icc(profile)
        return prepareSpace(space)
    }
}

extension WpImageDescriptionCreatorIcc: WpImageDescriptionCreatorIccV1Requests {
    func setIccFile(
        _ request: WaylandRequest<WpImageDescriptionCreatorIccV1Server>,
        icc_profile: consuming WaylandOwnedFileDescriptor, offset: UInt32, length: UInt32
    ) {
        guard result == nil else {
            request.postError(.alreadySet, message: "the ICC file is already set")
            return
        }
        guard length > 0, Int(length) <= Self.maximumSize else {
            request.postError(.badSize, message: "ICC profile of \(length) bytes")
            return
        }
        guard
            request.readFile(
                icc_profile, reserving: Int(length),
                work: { [prepareSpace] in Self.read($0, offset, length, prepareSpace) },
                finish: { [weak self] handle, outcome, _ in
                    switch outcome {
                    case .badFd:
                        handle.postError(
                            code: WpImageDescriptionCreatorIccV1Error.badFd.rawValue,
                            message: "the ICC file is not seekable and readable")
                    case .outOfFile:
                        handle.postError(
                            code: WpImageDescriptionCreatorIccV1Error.outOfFile.rawValue,
                            message: "offset + length exceeds the file's size")
                    default:
                        self?.result = outcome
                    }
                })
        else { request.postNoMemory(); return }
    }

    private nonisolated static func read(
        _ descriptor: Int32, _ offset: UInt32, _ length: UInt32,
        _ prepareSpace: WpColorManager.PrepareSpace
    ) -> Outcome {
        let access = fcntl(descriptor, F_GETFL) & O_ACCMODE
        var status = stat()
        guard access == O_RDONLY || access == O_RDWR, lseek(descriptor, 0, SEEK_CUR) >= 0,
            unsafe fstat(descriptor, &status) == 0,
            status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
        else { return .badFd }
        guard UInt64(offset) + UInt64(length) <= UInt64(max(0, status.st_size)) else {
            return .outOfFile
        }
        // pread initializes the returned prefix only. Discard a short
        // extent before parsing, without first zero-filling up to 32 MiB.
        let profile = Trace.zone("ICC read") {
            unsafe [UInt8](unsafeUninitializedCapacity: Int(length)) { buffer, initialized in
                initialized = 0
                while initialized < Int(length) {
                    let count = unsafe pread(
                        descriptor, buffer.baseAddress!.advanced(by: initialized),
                        min(Int(length) - initialized, 256 << 10), off_t(offset) + initialized)
                    if count > 0 {
                        initialized += count
                    } else if count == 0 || errno != EINTR {
                        return
                    }
                }
            }
        }
        guard profile.count == Int(length) else { return .failed }
        return Trace.zone("ICC validation") {
            guard let space = validate(profile, prepareSpace: prepareSpace) else {
                return .unsupported
            }
            return .ready(space)
        }
    }

    func create(
        _ request: WaylandRequest<WpImageDescriptionCreatorIccV1Server>,
        image_description: WlNewId<WpImageDescriptionV1Server>
    ) {
        guard let outcome = result else {
            request.postError(.incompleteSet, message: "no ICC file is set")
            return
        }
        switch outcome {
        case .ready(let space):
            WpImageDescription.create(
                image_description,
                record: ImageDescriptionRecord(space: space, information: nil))
        case .unsupported:
            WpImageDescription.create(
                image_description,
                failure: (.unsupported, "unsupported RGB display or color space profile"))
        default:
            WpImageDescription.create(
                image_description,
                failure: (.operatingSystem, "reading the ICC file failed"))
        }
    }
}

// MARK: - Parametric creator

@MainActor
final class WpImageDescriptionCreatorParams {
    private let version: Int32
    private var transfer: ColorManagementTransfer?
    private var primaries: DisplayPrimaries?
    private var luminances: (minimum: Double, maximum: Double, reference: Double)?
    private var masteringPrimaries: DisplayPrimaries?
    private var masteringLuminance: (minimum: Double, maximum: Double)?
    private var maxCLL: UInt32?
    private var maxFALL: UInt32?

    private let prepareSpace: WpColorManager.PrepareSpace

    init(version: Int32, prepareSpace: @escaping WpColorManager.PrepareSpace) {
        self.prepareSpace = prepareSpace
        self.version = version
    }

    private static func chromaticities(
        _ r_x: Int32, _ r_y: Int32, _ g_x: Int32, _ g_y: Int32, _ b_x: Int32, _ b_y: Int32,
        _ w_x: Int32, _ w_y: Int32
    ) -> DisplayPrimaries {
        func c(_ x: Int32, _ y: Int32) -> Chromaticity {
            Chromaticity(x: Double(x) / 1_000_000, y: Double(y) / 1_000_000)
        }
        return DisplayPrimaries(
            red: c(r_x, r_y), green: c(g_x, g_y), blue: c(b_x, b_y), white: c(w_x, w_y))
    }
}

extension WpImageDescriptionCreatorParams: WpImageDescriptionCreatorParamsV1Requests {
    func setTfNamed(
        _ request: WaylandRequest<WpImageDescriptionCreatorParamsV1Server>,
        tf: WpColorManagerV1TransferFunction
    ) {
        guard transfer == nil else {
            request.postError(.alreadySet, message: "the transfer function is already set")
            return
        }
        guard supportedTransferFunctions(version: version).contains(tf) else {
            request.postError(
                .invalidTf, message: "transfer function \(tf.rawValue) is not supported")
            return
        }
        transfer = .named(tf)
    }

    func setTfPower(
        _ request: WaylandRequest<WpImageDescriptionCreatorParamsV1Server>, eexp: UInt32
    ) {
        guard transfer == nil else {
            request.postError(.alreadySet, message: "the transfer function is already set")
            return
        }
        guard (10000...100_000).contains(eexp) else {
            request.postError(
                .invalidTf, message: "power \(Double(eexp) / 10000) is outside 1...10")
            return
        }
        transfer = .power(Double(eexp) / 10000)
    }

    func setPrimariesNamed(
        _ request: WaylandRequest<WpImageDescriptionCreatorParamsV1Server>,
        primaries name: WpColorManagerV1Primaries
    ) {
        guard primaries == nil else {
            request.postError(.alreadySet, message: "the primaries are already set")
            return
        }
        guard let named = colorManagementPrimaries[name] else {
            request.postError(
                .invalidPrimariesNamed, message: "primaries \(name.rawValue) are not supported")
            return
        }
        primaries = named
    }

    func setPrimaries(
        _ request: WaylandRequest<WpImageDescriptionCreatorParamsV1Server>, r_x: Int32, r_y: Int32,
        g_x: Int32, g_y: Int32, b_x: Int32, b_y: Int32, w_x: Int32, w_y: Int32
    ) {
        guard primaries == nil else {
            request.postError(.alreadySet, message: "the primaries are already set")
            return
        }
        primaries = Self.chromaticities(r_x, r_y, g_x, g_y, b_x, b_y, w_x, w_y)
    }

    func setLuminances(
        _ request: WaylandRequest<WpImageDescriptionCreatorParamsV1Server>, min_lum: UInt32,
        max_lum: UInt32, reference_lum: UInt32
    ) {
        guard luminances == nil else {
            request.postError(.alreadySet, message: "the luminances are already set")
            return
        }
        let minimum = Double(min_lum) / 10000
        guard Double(max_lum) > minimum, Double(reference_lum) > minimum else {
            request.postError(
                .invalidLuminance, message: "maximum and reference white must exceed the minimum")
            return
        }
        luminances = (minimum, Double(max_lum), Double(reference_lum))
    }

    func setMasteringDisplayPrimaries(
        _ request: WaylandRequest<WpImageDescriptionCreatorParamsV1Server>, r_x: Int32, r_y: Int32,
        g_x: Int32, g_y: Int32, b_x: Int32, b_y: Int32, w_x: Int32, w_y: Int32
    ) {
        guard masteringPrimaries == nil else {
            request.postError(.alreadySet, message: "the mastering primaries are already set")
            return
        }
        masteringPrimaries = Self.chromaticities(r_x, r_y, g_x, g_y, b_x, b_y, w_x, w_y)
    }

    func setMasteringLuminance(
        _ request: WaylandRequest<WpImageDescriptionCreatorParamsV1Server>, min_lum: UInt32,
        max_lum: UInt32
    ) {
        guard masteringLuminance == nil else {
            request.postError(.alreadySet, message: "the mastering luminance is already set")
            return
        }
        let minimum = Double(min_lum) / 10000
        guard Double(max_lum) > minimum else {
            request.postError(.invalidLuminance, message: "the maximum must exceed the minimum")
            return
        }
        masteringLuminance = (minimum, Double(max_lum))
    }

    func setMaxCll(
        _ request: WaylandRequest<WpImageDescriptionCreatorParamsV1Server>, max_cll: UInt32
    ) {
        guard maxCLL == nil else {
            request.postError(.alreadySet, message: "max_cll is already set")
            return
        }
        maxCLL = max_cll
    }

    func setMaxFall(
        _ request: WaylandRequest<WpImageDescriptionCreatorParamsV1Server>, max_fall: UInt32
    ) {
        guard maxFALL == nil else {
            request.postError(.alreadySet, message: "max_fall is already set")
            return
        }
        maxFALL = max_fall
    }

    func create(
        _ request: WaylandRequest<WpImageDescriptionCreatorParamsV1Server>,
        image_description: WlNewId<WpImageDescriptionV1Server>
    ) {
        guard let transfer, let primaries else {
            request.postError(
                .incompleteSet, message: "the transfer function and primaries must both be set")
            return
        }
        if let maxCLL, let maxFALL, maxFALL > maxCLL {
            request.postError(.invalidLuminance, message: "max_fall exceeds max_cll")
            return
        }
        var luminances = luminances ?? transfer.defaultLuminances
        if transfer == .named(.st2084Pq) { luminances.maximum = luminances.minimum + 10000 }
        let description = ImageDescriptionInformation.Parametric(
            primaries: primaries, transfer: transfer, luminances: luminances,
            targetPrimaries: masteringPrimaries ?? primaries,
            targetLuminance: masteringLuminance ?? (luminances.minimum, luminances.maximum),
            maxCLL: maxCLL, maxFALL: maxFALL)
        // The mastering display bounds its content, and the content's own
        // light level does so closer.
        let declared = [maxCLL.map(Double.init), masteringLuminance?.maximum]
            .compactMap { $0 }.filter { $0 > 0 }.min()
        let space = description.space
        if prepareSpace(space) == nil {
            WpImageDescription.create(
                image_description,
                failure: (.unsupported, "the primaries or transfer function do not convert"))
        } else {
            WpImageDescription.create(
                image_description,
                record: ImageDescriptionRecord(
                    space: space, peak: declared.map { $0 / luminances.reference },
                    information: nil))
        }
    }
}

// MARK: - Outputs

@MainActor
final class WpColorManagementOutput {
    private let resource: WaylandResourceHandle<WpColorManagementOutputV1Server>
    /// The output, or nil once its global is gone: the object is then inert.
    private weak var output: WlOutput?

    init(resource: WaylandResourceHandle<WpColorManagementOutputV1Server>, output: WlOutput?) {
        self.resource = resource
        self.output = output
    }

    /// The output's description changed; the output's next `done` follows.
    func descriptionChanged() {
        resource.sendImageDescriptionChanged()
    }
}

extension WpColorManagementOutput: WpColorManagementOutputV1Requests {
    func getImageDescription(
        _ request: WaylandRequest<WpColorManagementOutputV1Server>,
        image_description: WlNewId<WpImageDescriptionV1Server>
    ) {
        guard let output, output.isAdvertised else {
            WpImageDescription.create(
                image_description, failure: (.noOutput, "the output no longer exists"))
            return
        }
        WpImageDescription.create(
            image_description, record: output.colorDescription(parametric: false))
    }
}

// MARK: - Surfaces

@MainActor
final class WpColorManagementSurface {
    private let resource: WaylandResourceHandle<WpColorManagementSurfaceV1Server>
    private weak var surface: WlSurface?

    init(resource: WaylandResourceHandle<WpColorManagementSurfaceV1Server>, surface: WlSurface) {
        self.resource = resource
        self.surface = surface
    }

    isolated deinit {
        if let surface {
            // Destruction is an implicit unset.
            surface.setPendingColor(nil)
            surface.releaseAux(.colorManagement)
        }
    }
}

extension WpColorManagementSurface: WpColorManagementSurfaceV1Requests {
    func setImageDescription(
        _ request: WaylandRequest<WpColorManagementSurfaceV1Server>,
        image_description: WaylandBorrowedObject<WpImageDescriptionV1Server>,
        render_intent: WpColorManagerV1RenderIntent
    ) {
        guard let surface else {
            request.postError(.inert, message: "the wl_surface was destroyed")
            return
        }
        guard let record = image_description.owner(as: WpImageDescription.self)?.record else {
            request.postError(.imageDescription, message: "the image description is not ready")
            return
        }
        guard supportedIntents.contains(render_intent) else {
            request.postError(
                .renderIntent,
                message: "rendering intent \(render_intent.rawValue) is not supported")
            return
        }
        surface.setPendingColor(record.color)
    }

    func unsetImageDescription(_ request: WaylandRequest<WpColorManagementSurfaceV1Server>) {
        guard let surface else {
            request.postError(.inert, message: "the wl_surface was destroyed")
            return
        }
        surface.setPendingColor(nil)
    }
}

/// Tells a client the description its surface prefers: that of the output
/// it is mostly on, which the client can render to directly.
@MainActor
final class WpColorManagementSurfaceFeedback {
    private let resource: WaylandResourceHandle<WpColorManagementSurfaceFeedbackV1Server>
    private weak var surface: WlSurface?
    private var sentIdentity: UInt64

    init(
        resource: WaylandResourceHandle<WpColorManagementSurfaceFeedbackV1Server>,
        surface: WlSurface
    ) {
        self.resource = resource
        self.surface = surface
        sentIdentity = surface.preferredColorDescription(parametric: false).identity
    }

    /// Announce the surface's preferred description if it changed.
    func refresh() {
        guard let surface else { return }
        let identity = surface.preferredColorDescription(parametric: false).identity
        guard identity != sentIdentity else { return }
        sentIdentity = identity
        if resource.supportsPreferredChanged2 {
            resource.sendPreferredChanged2(
                identity_hi: UInt32(truncatingIfNeeded: identity >> 32),
                identity_lo: UInt32(truncatingIfNeeded: identity))
        } else {
            resource.sendPreferredChanged(identity: UInt32(truncatingIfNeeded: identity))
        }
    }
}

extension WpColorManagementSurfaceFeedback: WpColorManagementSurfaceFeedbackV1Requests {
    func getPreferred(
        _ request: WaylandRequest<WpColorManagementSurfaceFeedbackV1Server>,
        image_description: WlNewId<WpImageDescriptionV1Server>
    ) {
        guard let surface else {
            request.postError(.inert, message: "the wl_surface was destroyed")
            return
        }
        WpImageDescription.create(
            image_description, record: surface.preferredColorDescription(parametric: false))
    }

    func getPreferredParametric(
        _ request: WaylandRequest<WpColorManagementSurfaceFeedbackV1Server>,
        image_description: WlNewId<WpImageDescriptionV1Server>
    ) {
        guard let surface else {
            request.postError(.inert, message: "the wl_surface was destroyed")
            return
        }
        WpImageDescription.create(
            image_description, record: surface.preferredColorDescription(parametric: true))
    }
}
