/// A version 4 matrix/TRC ICC display profile of a panel with gamma 2.2:
/// D50-adapted colorants and the Bradford adaptation from D65 that recovers
/// the panel's white, as a calibration tool writes one.
struct DisplayProfile {
    /// The colorants' D50 XYZ: red, green, then blue.
    let colorants: [(Double, Double, Double)]

    /// A Display P3 panel.
    static let displayP3 = DisplayProfile(colorants: [
        (0.5151, 0.2412, -0.0011), (0.2919, 0.6922, 0.0419), (0.1572, 0.0666, 0.7841),
    ])

    /// A panel with sRGB's primaries.
    static let sRGB = DisplayProfile(colorants: [
        (0.4361, 0.2225, 0.0139), (0.3851, 0.7169, 0.0971), (0.1431, 0.0606, 0.7141),
    ])

    var bytes: [UInt8] {
        func be32(_ v: UInt32) -> [UInt8] {
            [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) }
        }
        func s15(_ v: Double) -> [UInt8] {
            be32(UInt32(bitPattern: Int32((v * 65536).rounded())))
        }
        func xyz(_ value: (Double, Double, Double)) -> [UInt8] {
            Array("XYZ ".utf8) + be32(0) + s15(value.0) + s15(value.1) + s15(value.2)
        }
        let curve = Array("curv".utf8) + be32(0) + be32(1) + [0x02, 0x33, 0, 0]  // 2.2
        let chad =
            Array("sf32".utf8) + be32(0)
            + [
                1.0479298, 0.0229469, -0.0501923, 0.0296278, 0.9904344, -0.0170738,
                -0.0092430, 0.0150552, 0.7518743,
            ].flatMap(s15)
        let tags: [(String, [UInt8])] = [
            ("rXYZ", xyz(colorants[0])),
            ("gXYZ", xyz(colorants[1])),
            ("bXYZ", xyz(colorants[2])),
            ("wtpt", xyz((0.9642, 1.0, 0.8249))),
            ("chad", chad),
            ("rTRC", curve), ("gTRC", curve), ("bTRC", curve),
        ]
        var table = be32(UInt32(tags.count))
        var data: [UInt8] = []
        var offset = 128 + 4 + 12 * tags.count
        for (signature, payload) in tags {
            table += Array(signature.utf8) + be32(UInt32(offset)) + be32(UInt32(payload.count))
            data += payload
            offset += payload.count
        }
        var header = [UInt8](repeating: 0, count: 128)
        header.replaceSubrange(0..<4, with: be32(UInt32(offset)))
        header[8] = 4
        header[9] = 0x20
        header.replaceSubrange(12..<16, with: Array("mntr".utf8))
        header.replaceSubrange(16..<20, with: Array("RGB ".utf8))
        header.replaceSubrange(20..<24, with: Array("XYZ ".utf8))
        header.replaceSubrange(36..<40, with: Array("acsp".utf8))
        header.replaceSubrange(68..<80, with: s15(0.9642) + s15(1.0) + s15(0.8249))
        return header + table + data
    }
}
