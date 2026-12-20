/// A CIE 1931 2° chromaticity.
package struct Chromaticity: Sendable, Hashable {
    package var x: Double
    package var y: Double

    package init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// The D65 white point every standard space here uses.
    package static let d65 = Chromaticity(x: 0.3127, y: 0.3290)
}

/// The chromaticities of a display's red, green, and blue primaries and of
/// its white point.
package struct DisplayPrimaries: Sendable, Hashable {
    package var red: Chromaticity
    package var green: Chromaticity
    package var blue: Chromaticity
    package var white: Chromaticity

    package init(red: Chromaticity, green: Chromaticity, blue: Chromaticity, white: Chromaticity) {
        self.red = red
        self.green = green
        self.blue = blue
        self.white = white
    }

    package static let sRGB = DisplayPrimaries(
        red: Chromaticity(x: 0.640, y: 0.330), green: Chromaticity(x: 0.300, y: 0.600),
        blue: Chromaticity(x: 0.150, y: 0.060), white: .d65)
    package static let displayP3 = DisplayPrimaries(
        red: Chromaticity(x: 0.680, y: 0.320), green: Chromaticity(x: 0.265, y: 0.690),
        blue: Chromaticity(x: 0.150, y: 0.060), white: .d65)
    package static let bt2020 = DisplayPrimaries(
        red: Chromaticity(x: 0.708, y: 0.292), green: Chromaticity(x: 0.170, y: 0.797),
        blue: Chromaticity(x: 0.131, y: 0.046), white: .d65)
}

/// How a display encodes linear light into the values it is sent.
package enum OutputTransferFunction: Sendable, Hashable {
    /// The IEC 61966-2-1 sRGB curve.
    case sRGB
    /// A pure power law with this exponent.
    case gamma(Double)
    /// SMPTE ST 2084.
    case perceptualQuantizer
    /// ITU-R BT.2100 hybrid log-gamma.
    case hybridLogGamma
    /// Measured tone response curves, one per channel: each maps linear light
    /// to the value sent, sampled at evenly spaced inputs over `0...1`.
    case toneCurves(red: [Float], green: [Float], blue: [Float])
}

/// A display's luminance range, in cd/m².
package struct OutputLuminance: Sendable, Hashable {
    package var minimum: Double
    /// The luminance of SDR white.
    package var referenceWhite: Double
    package var maximum: Double

    package init(minimum: Double, referenceWhite: Double, maximum: Double) {
        self.minimum = minimum
        self.referenceWhite = referenceWhite
        self.maximum = maximum
    }

    /// An uncharacterized desktop monitor: black at zero, white at 80 cd/m²,
    /// the sRGB reference display.
    package static let sRGBReference = OutputLuminance(
        minimum: 0, referenceWhite: 80, maximum: 80)
}

/// A conversion sampled on a cube: `size`³ RGB triples, red varying fastest,
/// mapping sRGB-encoded values over `0...1` to the values a display is sent.
/// A LUT-based ICC profile characterizes its display this way, replacing the
/// primaries and transfer function.
package struct OutputColorLUT: Sendable, Hashable {
    package var size: Int
    package var values: [Float]

    package init(size: Int, values: [Float]) {
        precondition(size >= 2 && values.count == size * size * size * 3)
        self.size = size
        self.values = values
    }

    /// The device values at grid point (`r`, `g`, `b`).
    package func value(r: Int, g: Int, b: Int) -> SIMD3<Float> {
        let base = ((b * size + g) * size + r) * 3
        return SIMD3(values[base], values[base + 1], values[base + 2])
    }
}

/// What a connected display and its connector report about color: the
/// display's EDID and DisplayID, and the connector's KMS properties. A backend
/// fact, the same for every mode the connector drives.
package struct DisplayColorFacts: Sendable, Hashable {
    /// The primaries and white point of the display's default colorimetry;
    /// nil when its EDID gives none.
    package var primaries: DisplayPrimaries?
    /// The display's default transfer exponent; nil when unknown.
    package var gamma: Double?
    /// The EOTFs the display accepts beyond traditional SDR gamma.
    package var supportsPQ: Bool
    package var supportsHLG: Bool
    /// Whether the display accepts BT.2020 RGB colorimetry.
    package var supportsBT2020: Bool
    /// The luminance the display's HDR static metadata asks content for, in
    /// cd/m²; zero when it gives none.
    package var desiredMaxLuminance: Double
    package var desiredMaxFrameAverageLuminance: Double
    package var desiredMinLuminance: Double
    /// The connector's `max bpc` range; nil when it has none.
    package var maxBitsPerComponent: ClosedRange<Int>?
    /// The connector's `Colorspace` values; empty when it has none.
    package var colorspaces: [String]
    /// Whether the connector takes `HDR_OUTPUT_METADATA`.
    package var acceptsHDRMetadata: Bool
    /// Why the display's EDID did not parse cleanly; nil when it did.
    package var edidFailure: String?

    package init(
        primaries: DisplayPrimaries? = nil, gamma: Double? = nil, supportsPQ: Bool = false,
        supportsHLG: Bool = false, supportsBT2020: Bool = false, desiredMaxLuminance: Double = 0,
        desiredMaxFrameAverageLuminance: Double = 0, desiredMinLuminance: Double = 0,
        maxBitsPerComponent: ClosedRange<Int>? = nil, colorspaces: [String] = [],
        acceptsHDRMetadata: Bool = false, edidFailure: String? = nil
    ) {
        self.primaries = primaries
        self.gamma = gamma
        self.supportsPQ = supportsPQ
        self.supportsHLG = supportsHLG
        self.supportsBT2020 = supportsBT2020
        self.desiredMaxLuminance = desiredMaxLuminance
        self.desiredMaxFrameAverageLuminance = desiredMaxFrameAverageLuminance
        self.desiredMinLuminance = desiredMinLuminance
        self.maxBitsPerComponent = maxBitsPerComponent
        self.colorspaces = colorspaces
        self.acceptsHDRMetadata = acceptsHDRMetadata
        self.edidFailure = edidFailure
    }

    /// A display that reports nothing: a virtual output, or one without EDID.
    package static let unreported = DisplayColorFacts()

    /// Whether the display and its connector can show HDR10: PQ, BT.2020,
    /// and the metadata that signals them.
    package var supportsHDR10: Bool {
        supportsPQ && supportsBT2020 && acceptsHDRMetadata
            && colorspaces.contains("BT2020_RGB")
    }
}

/// A display characterized by an ICC profile.
package struct ColorProfileCharacterization: Sendable, Hashable {
    package var primaries: DisplayPrimaries
    package var transfer: OutputTransferFunction
    /// The profile's absolute white luminance, when it records one.
    package var whiteLuminance: Double?
    /// A LUT profile's conversion; nil for a matrix profile.
    package var lut: OutputColorLUT?
    /// The profile itself, which the output advertises as its image
    /// description.
    package var profile: [UInt8]

    package init(
        primaries: DisplayPrimaries, transfer: OutputTransferFunction,
        whiteLuminance: Double? = nil, lut: OutputColorLUT? = nil, profile: [UInt8] = []
    ) {
        self.primaries = primaries
        self.transfer = transfer
        self.whiteLuminance = whiteLuminance
        self.lut = lut
        self.profile = profile
    }
}

/// What an HDR10 output signals its display: the luminance range and
/// primaries of the display it is mastered for, which is the display itself.
package struct HDRSignal: Sendable, Hashable {
    /// The display's own primaries, which the BT.2020 signal stays within.
    package var masteringPrimaries: DisplayPrimaries
    /// The display's luminance range, in cd/m².
    package var minimumLuminance: Double
    package var maximumLuminance: Double
    /// The highest frame-average luminance the display sustains, in cd/m².
    package var maximumFrameAverageLuminance: Double

    package init(
        masteringPrimaries: DisplayPrimaries, minimumLuminance: Double,
        maximumLuminance: Double, maximumFrameAverageLuminance: Double
    ) {
        self.masteringPrimaries = masteringPrimaries
        self.minimumLuminance = minimumLuminance
        self.maximumLuminance = maximumLuminance
        self.maximumFrameAverageLuminance = maximumFrameAverageLuminance
    }
}

/// A `wlr-gamma-control` ramp: per-channel tables of `size` entries mapping an
/// output's encoded values, evenly spaced over `0...1`, to the values it is
/// sent. The last color stage of the output's final pass.
package struct OutputGammaRamp: Sendable, Hashable {
    package let red: [UInt16]
    package let green: [UInt16]
    package let blue: [UInt16]

    package init(red: [UInt16], green: [UInt16], blue: [UInt16]) {
        precondition(
            red.count == Self.size && green.count == Self.size && blue.count == Self.size)
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// The entries of every channel, on every output.
    package static let size = 1024
}

/// What the desktop changes about an output's color beyond the display's own:
/// night light, then a client's gamma ramp.
package struct OutputColorAdjustment: Sendable, Hashable {
    /// The color temperature night light shifts white to, in kelvin; nil
    /// when night light is off.
    package var nightLightKelvin: Double?
    package var gammaRamp: OutputGammaRamp?

    package init(nightLightKelvin: Double? = nil, gammaRamp: OutputGammaRamp? = nil) {
        self.nightLightKelvin = nightLightKelvin
        self.gammaRamp = gammaRamp
    }
}

/// How an output shows color: what the final pass converts the working space
/// into. One value per output state, produced whole from the display's facts
/// and the configuration's profile.
package struct OutputColorState: Sendable, Hashable {
    package enum Source: Sendable, Hashable {
        /// The display's EDID.
        case edid
        /// The ICC profile at this path, which the configuration names.
        case iccProfile(String)
        /// No usable characterization: the sRGB reference display.
        case sRGBDefault
        /// The description the compositor prefers for a client's surface,
        /// which a client renders to so it shows without conversion.
        case surfacePreference
    }

    package var source: Source
    package var primaries: DisplayPrimaries
    package var transfer: OutputTransferFunction
    package var luminance: OutputLuminance
    /// A LUT profile's conversion, which replaces `primaries` and `transfer`
    /// in the final pass.
    package var lut: OutputColorLUT?
    /// The ICC profile that characterizes the output, when one does.
    package var iccProfile: [UInt8]?
    /// The highest bits per component the link can carry: the connector's
    /// `max bpc` maximum, eight when it has none.
    package var maxBitsPerComponent: Int
    /// Whether the output can run in HDR10.
    package var supportsHDR10: Bool
    /// What the output signals its display when it runs in HDR10; nil in
    /// SDR.
    package var hdr: HDRSignal?

    package init(
        source: Source, primaries: DisplayPrimaries, transfer: OutputTransferFunction,
        luminance: OutputLuminance, lut: OutputColorLUT? = nil, iccProfile: [UInt8]? = nil,
        maxBitsPerComponent: Int = 8, supportsHDR10: Bool = false, hdr: HDRSignal? = nil
    ) {
        self.source = source
        self.primaries = primaries
        self.transfer = transfer
        self.luminance = luminance
        self.lut = lut
        self.iccProfile = iccProfile
        self.maxBitsPerComponent = maxBitsPerComponent
        self.supportsHDR10 = supportsHDR10
        self.hdr = hdr
    }

    /// The working space's largest value the output shows before tone
    /// mapping: the display's peak over its reference white, one in SDR.
    package var headroom: Double {
        switch transfer {
        case .perceptualQuantizer, .hybridLogGamma:
            max(1, luminance.maximum / max(luminance.referenceWhite, 1))
        default: 1
        }
    }

    /// The sRGB reference display, whose final pass is an identity: what an
    /// uncharacterized output is.
    package static let sRGBDefault = OutputColorState(
        source: .sRGBDefault, primaries: .sRGB, transfer: .sRGB, luminance: .sRGBReference)

    /// The state of a display with `facts` in HDR10, with SDR white at
    /// `sdrWhite` cd/m²: BT.2020 and PQ, reference white at `sdrWhite` up to
    /// the display's peak, which is 1000 cd/m² when its EDID gives none.
    /// Nil when the display or its connector cannot run HDR10.
    package init?(hdrFacts facts: DisplayColorFacts, sdrWhite: Double) {
        guard facts.supportsHDR10 else { return nil }
        let peak = facts.desiredMaxLuminance > 0 ? facts.desiredMaxLuminance : 1_000
        let average =
            facts.desiredMaxFrameAverageLuminance > 0
            ? facts.desiredMaxFrameAverageLuminance : peak
        self.init(
            source: .edid, primaries: .bt2020, transfer: .perceptualQuantizer,
            luminance: OutputLuminance(
                minimum: facts.desiredMinLuminance, referenceWhite: min(sdrWhite, peak),
                maximum: peak),
            maxBitsPerComponent: facts.maxBitsPerComponent?.upperBound ?? 10,
            supportsHDR10: true,
            hdr: HDRSignal(
                masteringPrimaries: facts.primaries ?? .bt2020,
                minimumLuminance: facts.desiredMinLuminance, maximumLuminance: peak,
                maximumFrameAverageLuminance: average))
    }

    /// The state of a display with `facts`, characterized by `profile` when
    /// the configuration names one, which overrides its EDID.
    package init(facts: DisplayColorFacts, profile: (path: String, ColorProfileCharacterization)?) {
        let maxBits = facts.maxBitsPerComponent?.upperBound ?? 8
        let maxLuminance = facts.desiredMaxLuminance > 0 ? facts.desiredMaxLuminance : 80
        let luminance = OutputLuminance(
            minimum: facts.desiredMinLuminance,
            referenceWhite: min(80, maxLuminance), maximum: maxLuminance)
        if let (path, characterization) = profile {
            let white = characterization.whiteLuminance ?? luminance.referenceWhite
            self.init(
                source: .iccProfile(path), primaries: characterization.primaries,
                transfer: characterization.transfer,
                luminance: OutputLuminance(
                    minimum: luminance.minimum, referenceWhite: white,
                    maximum: max(white, luminance.maximum)),
                lut: characterization.lut, iccProfile: characterization.profile,
                maxBitsPerComponent: maxBits,
                supportsHDR10: facts.supportsHDR10)
        } else if let primaries = facts.primaries {
            self.init(
                source: .edid, primaries: primaries,
                transfer: facts.gamma.map(OutputTransferFunction.gamma) ?? .sRGB,
                luminance: luminance, maxBitsPerComponent: maxBits,
                supportsHDR10: facts.supportsHDR10)
        } else {
            self = .sRGBDefault
            maxBitsPerComponent = maxBits
            supportsHDR10 = facts.supportsHDR10
        }
    }
}

extension OutputColorState {
    /// One line for logs and `nucomp msg outputs`.
    package var summary: String {
        let source =
            switch self.source {
            case .edid: "EDID"
            case .iccProfile(let path): "ICC profile \(path)"
            case .sRGBDefault: "sRGB default"
            case .surfacePreference: "the compositor's preference"
            }
        let transfer =
            switch self.transfer {
            case .sRGB: "sRGB"
            case .gamma(let exponent): "gamma \(Self.format(exponent, 2))"
            case .perceptualQuantizer: "PQ"
            case .hybridLogGamma: "HLG"
            case .toneCurves(let red, _, _): "tone curves (\(red.count) points)"
            }
        func xy(_ c: Chromaticity) -> String { "\(Self.format(c.x, 4)),\(Self.format(c.y, 4))" }
        var line =
            "\(source): primaries R \(xy(primaries.red)) G \(xy(primaries.green)) "
            + "B \(xy(primaries.blue)) white \(xy(primaries.white)), \(transfer), "
            + "\(Self.format(luminance.minimum, 2))–\(Self.format(luminance.maximum, 0)) cd/m² "
            + "white \(Self.format(luminance.referenceWhite, 0)), "
            + "up to \(maxBitsPerComponent) bpc"
        if let lut { line += ", \(lut.size)³ LUT" }
        if hdr != nil {
            line += ", in HDR10"
        } else if supportsHDR10 {
            line += ", HDR10 capable"
        }
        return line
    }

    private static func format(_ value: Double, _ digits: Int) -> String {
        var scale = 1.0
        for _ in 0..<digits { scale *= 10 }
        let rounded = (value * scale).rounded() / scale
        guard digits > 0 else { return "\(Int(rounded))" }
        let whole = Int(rounded)
        var fraction = "\(Int(((rounded.magnitude - Double(whole.magnitude)) * scale).rounded()))"
        while fraction.count < digits { fraction = "0" + fraction }
        return "\(rounded < 0 && whole == 0 ? "-" : "")\(whole).\(fraction)"
    }
}
