internal import NucleusGraphics
import Glibc
import NucleusCompositorDrmC
internal import NucleusRenderer

/// What a connector is called and what is plugged into it: the kernel's
/// connector name; the make, model, and serial the display's EDID reports;
/// and the color the display and the connector describe.
struct DrmConnectorDescription: Sendable, Equatable {
    /// `DP-1`, `HDMI-A-1`, `eDP-1`: the connector type and its index among
    /// connectors of that type, as the kernel and every display tool name it.
    let name: String
    let make: String
    let model: String
    let serial: String
    let color: DisplayColorFacts

    /// The kernel's names for connector types, indexed by
    /// `DRM_MODE_CONNECTOR_*`, as `drm_connector_enum_list` spells them.
    private static let typeNames = [
        "Unknown", "VGA", "DVI-I", "DVI-D", "DVI-A", "Composite", "SVIDEO", "LVDS",
        "Component", "DIN", "DP", "HDMI-A", "HDMI-B", "TV", "eDP", "Virtual", "DSI",
        "DPI", "Writeback", "SPI", "USB",
    ]

    static func connectorName(type: UInt32, typeIndex: UInt32) -> String {
        let typeName = type < typeNames.count ? typeNames[Int(type)] : "Unknown"
        return "\(typeName)-\(typeIndex)"
    }

    /// The description of a connector whose display's EDID is `edid` and
    /// whose KMS properties are `properties`. An absent EDID leaves make,
    /// model, and serial empty and the display's color unreported; one that
    /// fails to parse also names why.
    init(
        connectorType: UInt32, connectorTypeIndex: UInt32, edid: [UInt8],
        properties: [DrmPropertyEntry] = []
    ) {
        name = Self.connectorName(type: connectorType, typeIndex: connectorTypeIndex)
        var color = DisplayColorFacts()
        let maxBpc = properties.first { $0.name == "max bpc" }?.range
        color.maxBitsPerComponent = maxBpc.map { Int($0.lowerBound)...Int($0.upperBound) }
        color.colorspaces = properties.first { $0.name == "Colorspace" }?.enumNames ?? []
        color.acceptsHDRMetadata = properties.contains { $0.name == "HDR_OUTPUT_METADATA" }
        guard !edid.isEmpty else {
            make = ""
            model = ""
            serial = ""
            self.color = color
            return
        }
        guard
            let info = edid.withUnsafeBytes({ bytes in
                unsafe di_info_parse_edid(bytes.baseAddress, bytes.count)
            })
        else {
            make = ""
            model = ""
            serial = ""
            color.edidFailure = "the EDID is not a valid EDID (\(edid.count) bytes)"
            self.color = color
            return
        }
        defer { unsafe di_info_destroy(info) }
        make = unsafe Self.take(di_info_get_make(info))
        model = unsafe Self.take(di_info_get_model(info))
        serial = unsafe Self.take(di_info_get_serial(info))
        if let failure = unsafe di_info_get_failure_msg(info) {
            color.edidFailure = unsafe String(cString: failure)
        }

        let primaries = unsafe di_info_get_default_color_primaries(info).pointee
        if primaries.has_primaries {
            func xy(_ c: di_chromaticity_cie1931) -> Chromaticity {
                Chromaticity(x: Double(c.x), y: Double(c.y))
            }
            color.primaries = DisplayPrimaries(
                red: xy(primaries.primary.0), green: xy(primaries.primary.1),
                blue: xy(primaries.primary.2),
                white: primaries.has_default_white_point ? xy(primaries.default_white) : .d65)
        }
        let gamma = unsafe di_info_get_default_gamma(info)
        color.gamma = gamma > 0 ? Double(gamma) : nil
        let hdr = unsafe di_info_get_hdr_static_metadata(info).pointee
        color.supportsPQ = hdr.pq
        color.supportsHLG = hdr.hlg
        color.desiredMaxLuminance = Double(hdr.desired_content_max_luminance)
        color.desiredMaxFrameAverageLuminance = Double(
            hdr.desired_content_max_frame_avg_luminance)
        color.desiredMinLuminance = Double(hdr.desired_content_min_luminance)
        color.supportsBT2020 = unsafe di_info_get_supported_signal_colorimetry(info).pointee
            .bt2020_rgb
        self.color = color
    }

    /// Copy and free a string libdisplay-info allocated.
    private static func take(_ string: UnsafeMutablePointer<CChar>?) -> String {
        guard let string = unsafe string else { return "" }
        defer { unsafe free(string) }
        return unsafe String(cString: string)
    }
}
