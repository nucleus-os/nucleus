import Glibc
import NucleusCompositorDrmC

/// What a connector is called and what is plugged into it: the kernel's
/// connector name, and the make, model, and serial its EDID reports.
struct DrmConnectorIdentity: Sendable, Equatable {
    /// `DP-1`, `HDMI-A-1`, `eDP-1`: the connector type and its index among
    /// connectors of that type, as the kernel and every display tool name it.
    let name: String
    let make: String
    let model: String
    let serial: String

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

    /// The identity of a connector whose EDID is `edid`; an absent or
    /// unparseable EDID leaves make, model, and serial empty.
    init(connectorType: UInt32, connectorTypeIndex: UInt32, edid: [UInt8]) {
        name = Self.connectorName(type: connectorType, typeIndex: connectorTypeIndex)
        guard !edid.isEmpty,
            let info = edid.withUnsafeBytes({ bytes in
                unsafe di_info_parse_edid(bytes.baseAddress, bytes.count)
            })
        else {
            make = ""
            model = ""
            serial = ""
            return
        }
        defer { unsafe di_info_destroy(info) }
        make = unsafe Self.take(di_info_get_make(info))
        model = unsafe Self.take(di_info_get_model(info))
        serial = unsafe Self.take(di_info_get_serial(info))
    }

    /// Copy and free a string libdisplay-info allocated.
    private static func take(_ string: UnsafeMutablePointer<CChar>?) -> String {
        guard let string = unsafe string else { return "" }
        defer { unsafe free(string) }
        return unsafe String(cString: string)
    }
}
