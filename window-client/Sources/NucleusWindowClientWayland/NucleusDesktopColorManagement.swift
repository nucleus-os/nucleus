// The window client's side of wp_color_manager_v1. A surface declares the
// color space its buffers are in, and learns the space the compositor
// prefers for it: that of the output it is mostly on, which it can show
// without converting.

#if os(Linux)
package import WaylandClientDispatch
package import WaylandProtocolTypes

/// The compositor's color manager and what it supports, as it advertised on
/// bind.
@MainActor
@safe
package final class NucleusDesktopColorManager: WpColorManagerV1Events {
    package let proxy: WaylandProxy<WpColorManagerV1Client>
    private(set) var features: Set<WpColorManagerV1Feature> = []
    private(set) var transferFunctions: Set<WpColorManagerV1TransferFunction> = []
    private(set) var primaries: Set<WpColorManagerV1Primaries> = []
    private(set) var intents: Set<WpColorManagerV1RenderIntent> = []

    init(proxy: WaylandProxy<WpColorManagerV1Client>) {
        self.proxy = proxy
        try? proxy.installListener(self)
    }

    /// The named transfer function for sRGB-encoded content: the IEC
    /// 61966-2-1 curve, as the manager's version names it.
    var sRGBTransfer: WpColorManagerV1TransferFunction? {
        [.compoundPower24, .srgb].first { transferFunctions.contains($0) }
    }

    /// Whether surfaces can declare and learn descriptions through
    /// parametric descriptions with the perceptual intent.
    var supportsSurfaceDescriptions: Bool {
        features.contains(.parametric) && intents.contains(.perceptual)
            && primaries.contains(.srgb) && sRGBTransfer != nil
    }

    package func supportedIntent(
        _ proxy: WaylandBorrowedProxy<WpColorManagerV1Client>,
        render_intent: WpColorManagerV1RenderIntent
    ) {
        intents.insert(render_intent)
    }

    package func supportedFeature(
        _ proxy: WaylandBorrowedProxy<WpColorManagerV1Client>, feature: WpColorManagerV1Feature
    ) {
        features.insert(feature)
    }

    package func supportedTfNamed(
        _ proxy: WaylandBorrowedProxy<WpColorManagerV1Client>, tf: WpColorManagerV1TransferFunction
    ) {
        transferFunctions.insert(tf)
    }

    package func supportedPrimariesNamed(
        _ proxy: WaylandBorrowedProxy<WpColorManagerV1Client>, primaries: WpColorManagerV1Primaries
    ) {
        self.primaries.insert(primaries)
    }

    package func done(_ proxy: WaylandBorrowedProxy<WpColorManagerV1Client>) {}
}

/// An image description as its information events describe it.
package struct NucleusDesktopImageDescription: Sendable, Equatable {
    /// The transfer function, as the description names it.
    package enum Transfer: Sendable, Equatable {
        case named(WpColorManagerV1TransferFunction)
        /// A power law with this exponent.
        case power(Double)
    }

    /// Red, green, blue, and white chromaticities, x then y.
    package var primaries: [Double]
    package var transfer: Transfer
    /// cd/m²: minimum, maximum, reference white.
    package var luminances: (minimum: Double, maximum: Double, reference: Double)
    /// The brightest the display it is meant for shows, in cd/m², when the
    /// description says.
    package var targetMaximumLuminance: Double? = nil

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.primaries == rhs.primaries && lhs.transfer == rhs.transfer
            && lhs.luminances == rhs.luminances
            && lhs.targetMaximumLuminance == rhs.targetMaximumLuminance
    }

    /// How far above reference white the display it describes shows, as a
    /// multiple of it: its peak over its reference white for PQ and HLG, one
    /// for any SDR curve.
    package var headroom: Double {
        switch transfer {
        case .named(.st2084Pq), .named(.hlg):
            let peak = targetMaximumLuminance ?? luminances.maximum
            return max(1, peak / max(luminances.reference, 1))
        default:
            return 1
        }
    }
}

/// One `wp_image_description_v1` the client made or was given, ready to tag
/// a surface with once the compositor says so.
@MainActor
@safe
package final class NucleusDesktopImageDescriptionObject: WpImageDescriptionV1Events {
    package let proxy: WaylandProxy<WpImageDescriptionV1Client>
    /// The compositor's identity for the description, once it is ready.
    package private(set) var identity: UInt64?
    private var onReady: ((NucleusDesktopImageDescriptionObject) -> Void)?
    private var onFailed: (() -> Void)?

    init?(
        proxy: WaylandProxy<WpImageDescriptionV1Client>,
        onReady: @escaping (NucleusDesktopImageDescriptionObject) -> Void,
        onFailed: @escaping () -> Void = {}
    ) {
        self.proxy = proxy
        self.onReady = onReady
        self.onFailed = onFailed
        guard (try? proxy.installListener(self)) != nil else { return nil }
    }

    isolated deinit {
        try? proxy.destroy()
    }

    package func failed(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionV1Client>, cause: WpImageDescriptionV1Cause,
        msg: String
    ) {
        onReady = nil
        onFailed?()
        onFailed = nil
    }

    package func ready(_ proxy: WaylandBorrowedProxy<WpImageDescriptionV1Client>, identity: UInt32)
    {
        becameReady(UInt64(identity))
    }

    package func ready2(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionV1Client>, identity_hi: UInt32,
        identity_lo: UInt32
    ) {
        becameReady(UInt64(identity_hi) << 32 | UInt64(identity_lo))
    }

    private func becameReady(_ identity: UInt64) {
        self.identity = identity
        onFailed = nil
        let onReady = self.onReady
        self.onReady = nil
        onReady?(self)
    }
}

/// Collects a description's information events until `done`.
@MainActor
@safe
private final class ImageDescriptionInformation: WpImageDescriptionInfoV1Events {
    private let proxy: WaylandProxy<WpImageDescriptionInfoV1Client>
    private var primaries: [Double]?
    private var transfer: NucleusDesktopImageDescription.Transfer?
    private var luminances: (minimum: Double, maximum: Double, reference: Double)?
    private var targetMaximumLuminance: Double?
    private var onDone: ((NucleusDesktopImageDescription?) -> Void)?

    init?(
        proxy: WaylandProxy<WpImageDescriptionInfoV1Client>,
        onDone: @escaping (NucleusDesktopImageDescription?) -> Void
    ) {
        self.proxy = proxy
        self.onDone = onDone
        guard (try? proxy.installListener(self)) != nil else { return nil }
    }

    func done(_ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>) {
        let description = primaries.flatMap { primaries in
            transfer.map { transfer in
                NucleusDesktopImageDescription(
                    primaries: primaries, transfer: transfer,
                    luminances: luminances ?? Self.defaultLuminances(transfer),
                    targetMaximumLuminance: targetMaximumLuminance)
            }
        }
        let onDone = self.onDone
        self.onDone = nil
        onDone?(description)
    }

    /// What the protocol implies when a description states no luminances.
    private static func defaultLuminances(
        _ transfer: NucleusDesktopImageDescription.Transfer
    ) -> (minimum: Double, maximum: Double, reference: Double) {
        switch transfer {
        case .named(.bt1886): (0.01, 100, 100)
        case .named(.st2084Pq): (0.005, 10000, 203)
        case .named(.hlg): (0.005, 1000, 203)
        default: (0.2, 80, 80)
        }
    }

    func iccFile(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>,
        icc: consuming WaylandClientOwnedFileDescriptor, icc_size: UInt32
    ) {
        // Parametric descriptions are what the client asks for; a profile
        // closes on release.
        _ = consume icc
    }

    func primaries(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>, r_x: Int32, r_y: Int32,
        g_x: Int32, g_y: Int32, b_x: Int32, b_y: Int32, w_x: Int32, w_y: Int32
    ) {
        primaries = [r_x, r_y, g_x, g_y, b_x, b_y, w_x, w_y].map { Double($0) / 1_000_000 }
    }

    func primariesNamed(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>,
        primaries: WpColorManagerV1Primaries
    ) {}

    func tfPower(_ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>, eexp: UInt32) {
        transfer = .power(Double(eexp) / 10000)
    }

    func tfNamed(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>,
        tf: WpColorManagerV1TransferFunction
    ) {
        transfer = .named(tf)
    }

    func luminances(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>, min_lum: UInt32,
        max_lum: UInt32, reference_lum: UInt32
    ) {
        luminances = (Double(min_lum) / 10000, Double(max_lum), Double(reference_lum))
    }

    func targetPrimaries(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>, r_x: Int32, r_y: Int32,
        g_x: Int32, g_y: Int32, b_x: Int32, b_y: Int32, w_x: Int32, w_y: Int32
    ) {}

    func targetLuminance(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>, min_lum: UInt32,
        max_lum: UInt32
    ) {
        targetMaximumLuminance = Double(max_lum)
    }

    func targetMaxCll(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>, max_cll: UInt32
    ) {}

    func targetMaxFall(
        _ proxy: WaylandBorrowedProxy<WpImageDescriptionInfoV1Client>, max_fall: UInt32
    ) {}
}

/// One surface's color management: the description it declares and the one
/// the compositor prefers for it.
///
/// The surface declares sRGB until the owner tags it otherwise. The
/// preferred description is resolved to its parameters, which the owner
/// renders to when it can show them; it then tags the frames it renders so
/// with that description.
@MainActor
@safe
package final class NucleusDesktopSurfaceColor: WpColorManagementSurfaceFeedbackV1Events {
    private let manager: NucleusDesktopColorManager
    private let surface: WaylandProxy<WpColorManagementSurfaceV1Client>
    private let feedback: WaylandProxy<WpColorManagementSurfaceFeedbackV1Client>
    /// sRGB, the space the client draws in unless it follows the
    /// preferred description.
    package private(set) var sRGB: NucleusDesktopImageDescriptionObject?
    /// The compositor's preferred description for the surface and its
    /// parameters, once resolved.
    package private(set) var preferred:
        (object: NucleusDesktopImageDescriptionObject, description: NucleusDesktopImageDescription)?
    private var resolving: NucleusDesktopImageDescriptionObject?
    private var information: ImageDescriptionInformation?
    private var declared: ObjectIdentifier?
    /// Called when the preferred description changes.
    package var onPreferredChanged: (() -> Void)?

    /// Color management for `surface`, or nil when the compositor cannot
    /// describe surfaces parametrically.
    package init?(
        surface: WaylandProxy<WlSurfaceClient>, connection: NucleusDesktopConnection
    ) {
        guard let manager = connection.colorManager, manager.supportsSurfaceDescriptions,
            let colorSurface = try? manager.proxy.getSurface(surface: surface),
            let feedback = try? manager.proxy.getSurfaceFeedback(surface: surface)
        else { return nil }
        self.manager = manager
        self.surface = colorSurface
        self.feedback = feedback
        guard (try? feedback.installListener(self)) != nil else { return nil }
        sRGB = makeSRGB()
        requestPreferred()
    }

    isolated deinit {
        try? feedback.destroy()
        try? surface.destroy()
    }

    /// Declare `description` for the buffer the next commit attaches.
    package func declare(_ description: NucleusDesktopImageDescriptionObject) {
        let id = ObjectIdentifier(description)
        guard id != declared, description.identity != nil else { return }
        do {
            try surface.setImageDescription(
                image_description: description.proxy, render_intent: .perceptual)
            declared = id
        } catch {}
    }

    private func makeSRGB() -> NucleusDesktopImageDescriptionObject? {
        guard let transfer = manager.sRGBTransfer,
            let creator = try? manager.proxy.createParametricCreator()
        else { return nil }
        do {
            try creator.setTfNamed(tf: transfer)
            try creator.setPrimariesNamed(primaries: .srgb)
            return NucleusDesktopImageDescriptionObject(
                proxy: try creator.create(), onReady: { _ in })
        } catch {
            return nil
        }
    }

    private func requestPreferred() {
        guard let proxy = try? feedback.getPreferredParametric() else { return }
        resolving = NucleusDesktopImageDescriptionObject(
            proxy: proxy,
            onReady: { [weak self] object in self?.resolve(object) },
            onFailed: { [weak self] in self?.resolving = nil })
    }

    private func resolve(_ object: NucleusDesktopImageDescriptionObject) {
        guard object === resolving, let proxy = try? object.proxy.getInformation() else { return }
        information = ImageDescriptionInformation(proxy: proxy) {
            [weak self, weak object] description in
            guard let self, let object, object === self.resolving else { return }
            self.resolving = nil
            self.information = nil
            guard let description else { return }
            if let current = self.preferred, current.description == description { return }
            self.preferred = (object, description)
            self.onPreferredChanged?()
        }
    }

    package func preferredChanged(
        _ proxy: WaylandBorrowedProxy<WpColorManagementSurfaceFeedbackV1Client>, identity: UInt32
    ) {
        requestPreferred()
    }

    package func preferredChanged2(
        _ proxy: WaylandBorrowedProxy<WpColorManagementSurfaceFeedbackV1Client>,
        identity_hi: UInt32, identity_lo: UInt32
    ) {
        requestPreferred()
    }
}
#endif
