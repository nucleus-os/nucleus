#if os(Linux)
import Glibc
package import WaylandClientDispatch
package import WaylandProtocolTypes

/// One format/modifier pair advertised by the compositor's v4+ DMA-BUF
/// feedback table.
package struct BitmeadowDesktopDmaBufFormat:
    Sendable, Equatable, Hashable
{
    package let format: UInt32
    package let modifier: UInt64

    package init(format: UInt32, modifier: UInt64) {
        self.format = format
        self.modifier = modifier
    }
}

/// One tranche of DMA-BUF feedback: the format/modifier pairs the
/// compositor prefers for its target device, in the compositor's order.
/// A scanout tranche holds the layouts an output can display directly.
package struct BitmeadowDesktopDmaBufTranche: Sendable, Equatable {
    package let formats: [BitmeadowDesktopDmaBufFormat]
    package let targetDevice: UInt64?
    package let isScanout: Bool

    package init(formats: [BitmeadowDesktopDmaBufFormat], targetDevice: UInt64?, isScanout: Bool) {
        self.targetDevice = targetDevice
        self.formats = formats
        self.isScanout = isScanout
    }
}

/// A `zwp_linux_dmabuf_feedback_v1` object: the compositor's default
/// feedback or one surface's. Each `done` publishes the tranches in order,
/// most preferred first.
@MainActor
@safe
package final class BitmeadowDesktopDmaBufFeedback:
    ZwpLinuxDmabufFeedbackV1Events
{
    private let proxy: WaylandProxy<ZwpLinuxDmabufFeedbackV1Client>
    private let onTranchesChanged: ([BitmeadowDesktopDmaBufTranche]) -> Void
    private let onMainDeviceChanged: (UInt64?) -> Void
    private var formatTable: [BitmeadowDesktopDmaBufFormat] = []
    private var pendingIndices: [UInt16] = []
    private var pendingDevice: UInt64?
    private var pendingMain: UInt64?
    private var pendingFlags: ZwpLinuxDmabufFeedbackV1TrancheFlags = []
    private var pendingTranches: [BitmeadowDesktopDmaBufTranche] = []

    package init(
        proxy: WaylandProxy<ZwpLinuxDmabufFeedbackV1Client>,
        onTranchesChanged:
            @escaping ([BitmeadowDesktopDmaBufTranche]) -> Void,
        onMainDeviceChanged: @escaping (UInt64?) -> Void = { _ in }
    ) {
        self.proxy = proxy
        self.onTranchesChanged = onTranchesChanged
        self.onMainDeviceChanged = onMainDeviceChanged
    }

    isolated deinit {
        try? proxy.destroy()
    }

    package func start() -> Bool {
        do {
            try proxy.installListener(self)
            return true
        } catch {
            return false
        }
    }

    package func done(
        _ proxy:
            WaylandBorrowedProxy<ZwpLinuxDmabufFeedbackV1Client>
    ) {
        onMainDeviceChanged(pendingMain)
        onTranchesChanged(pendingTranches)
        pendingMain = nil
        pendingTranches.removeAll(keepingCapacity: true)
    }

    package func formatTable(
        _ proxy:
            WaylandBorrowedProxy<ZwpLinuxDmabufFeedbackV1Client>,
        fd: consuming WaylandClientOwnedFileDescriptor,
        size: UInt32
    ) {
        let descriptor = fd.take()
        defer { _ = close(descriptor) }
        formatTable = Self.readFormatTable(
            descriptor: descriptor, size: size)
    }

    package func mainDevice(
        _ proxy:
            WaylandBorrowedProxy<ZwpLinuxDmabufFeedbackV1Client>,
        device: WaylandClientArrayView
    ) {
        pendingMain = Self.decodeDevice(device)
    }

    package func trancheDone(
        _ proxy:
            WaylandBorrowedProxy<ZwpLinuxDmabufFeedbackV1Client>
    ) {
        let formats = pendingIndices.compactMap { index in
            Int(index) < formatTable.count ? formatTable[Int(index)] : nil
        }
        pendingTranches.append(
            BitmeadowDesktopDmaBufTranche(
                formats: formats, targetDevice: pendingDevice,
                isScanout: pendingFlags.contains(.scanout)))
        pendingDevice = nil
        pendingIndices.removeAll(keepingCapacity: true)
        pendingFlags = []
    }

    package func trancheTargetDevice(
        _ proxy:
            WaylandBorrowedProxy<ZwpLinuxDmabufFeedbackV1Client>,
        device: WaylandClientArrayView
    ) {
        pendingDevice = Self.decodeDevice(device)
    }

    package func trancheFormats(
        _ proxy:
            WaylandBorrowedProxy<ZwpLinuxDmabufFeedbackV1Client>,
        indices: WaylandClientArrayView
    ) {
        pendingIndices =
            indices.copiedElements(of: UInt16.self) ?? []
    }

    package func trancheFlags(
        _ proxy:
            WaylandBorrowedProxy<ZwpLinuxDmabufFeedbackV1Client>,
        flags: ZwpLinuxDmabufFeedbackV1TrancheFlags
    ) {
        pendingFlags = flags
    }

    static func readFormatTable(
        descriptor: Int32,
        size: UInt32
    ) -> [BitmeadowDesktopDmaBufFormat] {
        let entrySize = 16
        guard descriptor >= 0,
            size > 0,
            size <= 1_048_576,
            Int(size).isMultiple(of: entrySize)
        else { return [] }
        var bytes = [UInt8](repeating: 0, count: Int(size))
        let byteCount = bytes.count
        var offset = 0
        while offset < byteCount {
            let count = bytes.withUnsafeMutableBytes {
                unsafe pread(
                    descriptor,
                    $0.baseAddress!.advanced(by: offset),
                    byteCount - offset,
                    off_t(offset))
            }
            guard count > 0 else { return [] }
            offset += count
        }
        var formats: [BitmeadowDesktopDmaBufFormat] = []
        formats.reserveCapacity(bytes.count / entrySize)
        for base in stride(
            from: 0, to: bytes.count, by: entrySize)
        {
            let format = loadUInt32LE(bytes, at: base)
            let modifier = loadUInt64LE(bytes, at: base + 8)
            formats.append(
                BitmeadowDesktopDmaBufFormat(
                    format: format, modifier: modifier))
        }
        return formats
    }

    static func decodeDevice(
        _ device: WaylandClientArrayView
    ) -> UInt64? {
        guard
            let values =
                device.copiedElements(of: dev_t.self)
        else { return nil }
        return decodeDeviceElements(values)
    }

    static func decodeDeviceElements(
        _ values: [dev_t]
    ) -> UInt64? {
        values.count == 1 ? UInt64(values[0]) : nil
    }

    private static func loadUInt32LE(
        _ bytes: [UInt8], at index: Int
    ) -> UInt32 {
        UInt32(bytes[index])
            | UInt32(bytes[index + 1]) << 8
            | UInt32(bytes[index + 2]) << 16
            | UInt32(bytes[index + 3]) << 24
    }

    private static func loadUInt64LE(
        _ bytes: [UInt8], at index: Int
    ) -> UInt64 {
        var result: UInt64 = 0
        for byte in 0..<8 {
            result |=
                UInt64(bytes[index + byte])
                << UInt64(byte * 8)
        }
        return result
    }
}
#endif
