import NucleusGraphics
internal import NucleusRendering
import Testing

@Suite struct ClientUploadTests {
    private final class Staging: ClientStaging {
        let descriptor: Int32 = -1
        let byteCount = 96
        let isRetired = false
    }

    @Test func transferCountsOnlyPixelBytesInSelectedRows() throws {
        func bytes(_ rows: [Range<Int>]?) throws -> UInt64 {
            let upload = ClientUpload(
                staging: Staging(), width: 3, height: 6, stride: 16,
                format: .premultipliedBGRA, rows: rows, lease: nil, receipt: ClientUploadReceipt())
            return try #require(upload).transferBytes
        }
        #expect(try bytes(nil) == 72)
        #expect(try bytes([0..<2, 5..<6]) == 36)
    }
}
