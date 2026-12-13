/// Buffer layout shared by checked SHM reads and writes.
package struct WaylandShmMetadata: Equatable, Sendable {
    package let format: UInt32
    package let width: Int
    package let height: Int
    package let stride: Int
    package let byteCount: Int

    package init(
        format: UInt32,
        width: Int,
        height: Int,
        stride: Int,
        byteCount: Int
    ) {
        self.format = format
        self.width = width
        self.height = height
        self.stride = stride
        self.byteCount = byteCount
    }

    package init?(
        format: UInt32,
        width: Int32,
        height: Int32,
        stride: Int32
    ) {
        guard width > 0, height > 0, stride >= 0 else {
            return nil
        }
        let (byteCount, overflow) =
            Int(stride).multipliedReportingOverflow(by: Int(height))
        guard !overflow else { return nil }
        self.init(
            format: format,
            width: Int(width),
            height: Int(height),
            stride: Int(stride),
            byteCount: byteCount)
    }
}
