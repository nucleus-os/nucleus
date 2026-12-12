import Testing

@testable import NucleusCompositorWaylandRuntime

@Suite struct XwaylandSettingsTests {
    struct Setting: Equatable {
        let name: String
        let value: Int32
    }

    // Decode an XSETTINGS payload back to (serial, settings) by walking the same
    // layout the serializer writes. Test-only — the compositor only ever writes.
    private func decode(_ b: [UInt8]) -> (serial: UInt32, settings: [Setting])? {
        guard b.count >= 12, b[0] == 0 else { return nil }  // LSBFirst
        func le16(_ o: Int) -> UInt16 { UInt16(b[o]) | (UInt16(b[o + 1]) << 8) }
        func le32(_ o: Int) -> UInt32 {
            UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16)
                | (UInt32(b[o + 3]) << 24)
        }
        let serial = le32(4)
        let count = le32(8)
        var o = 12
        var out: [Setting] = []
        for _ in 0..<count {
            guard o + 4 <= b.count else { return nil }
            guard b[o] == 0 else { return nil }
            let nameLen = Int(le16(o + 2))  // [0]=type [1]=unused [2..3]=name_len
            o += 4
            guard o + nameLen <= b.count else { return nil }
            let name = String(decoding: b[o..<(o + nameLen)], as: UTF8.self)
            o += nameLen
            o += (4 - (nameLen % 4)) % 4  // skip name padding to 4-byte boundary
            guard o + 8 <= b.count else { return nil }
            guard le32(o) == serial else { return nil }
            let value = Int32(bitPattern: le32(o + 4))  // [o..3]=serial [o+4..7]=value
            o += 8
            out.append(Setting(name: name, value: value))
        }
        guard o == b.count else { return nil }
        return (serial, out)
    }

    @Test func toolkitSettings() throws {
        for (scale, dpi, factor, unscaled): (Double, Int32, Int32, Int32) in [
            (0, 98304, 1, 98304), (1, 98304, 1, 98304), (1.5, 147456, 2, 65536),
        ] {
            let blob = serializeXSettings(scale: scale, serial: 0x12345678)
            let decoded = try #require(decode(blob))
            #expect(decoded.serial == 0x12345678)
            #expect(
                decoded.settings == [
                    Setting(name: "Xft/DPI", value: dpi),
                    Setting(name: "Gdk/WindowScalingFactor", value: factor),
                    Setting(name: "Gdk/UnscaledDPI", value: unscaled),
                ])
        }
    }

    @Test func resourceManager() {
        let normal = resourceManagerString(scale: 1)
        let doubled = resourceManagerString(scale: 2)
        #expect(normal.hasPrefix("Xft.dpi:\t96\n"))
        #expect(normal.contains("Xcursor.size:\t24\n"))
        #expect(doubled.hasPrefix("Xft.dpi:\t192\n"))
        #expect(doubled.contains("Xcursor.size:\t48\n"))
    }
}
