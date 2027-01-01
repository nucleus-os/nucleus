import BitmeadowGraphics

// Exercise the signed index and unsigned command limits without allocating
// the declared regions. Both largest valid slices end on a four-byte boundary.
let last32 = PaintPayloadHeader(scalarCount: 536_870_907)
precondition(PaintPayload.byteCount(for: last32) == 2_147_483_644)
let beyond32 = PaintPayloadHeader(scalarCount: 536_870_908)
let lastCommand = PaintPayloadHeader(scalarCount: 1_073_741_819)
#if arch(wasm32)
precondition(PaintPayload.byteCount(for: beyond32) == nil)
precondition(PaintPayload.byteCount(for: lastCommand) == nil)
#else
precondition(PaintPayload.byteCount(for: beyond32) == 2_147_483_648)
precondition(PaintPayload.byteCount(for: lastCommand) == 4_294_967_292)
#endif
precondition(PaintPayload.byteCount(for: .init(scalarCount: 1_073_741_820)) == nil)
precondition(PaintPayload.byteCount(for: .init(verbCount: .max)) == nil)
precondition(PaintPayload.byteCount(for: .init(pointCount: .max)) == nil)
precondition(PaintPayload.byteCount(for: .init(colorCount: .max)) == nil)

let header = PaintPayloadHeader(verbCount: 3, pointCount: 4, scalarCount: 1, colorCount: 1)
let color = Color(r: 1.25, g: -0.5, b: 0, a: 1, in: .extendedSRGB)
var blob: [UInt8] = []
guard let empty = PaintPayload.append(to: &blob),
    let slice = PaintPayload.append(
        to: &blob, verbs: [.move, .line, .close], points: [-2, 1, 4, 3],
        scalars: [0.5], colors: [color]),
    let regions = PaintPayload.decode(blob, offset: slice.offset, length: slice.length)
else { preconditionFailure("Valid paint slice rejected") }
precondition(slice.offset == empty.length && slice.length == 56)
precondition(PaintPayload.byteCount(for: header) == Int(slice.length))
precondition(regions.verbs == [.move, .line, .close] && regions.points == [-2, 1, 4, 3])
precondition(regions.scalars == [0.5] && regions.colors == [color])
print(slice.offset, slice.length, regions.points, regions.scalars, regions.colors[0].r)

let before = blob
precondition(PaintPayload.append(to: &blob, verbs: [.cubic], points: [0, 1]) == nil)
precondition(blob == before)
for (offset, length): (UInt32, UInt32) in [
    (.max, 16), (1, .max), (2_147_483_640, 16), (slice.offset, slice.length + 1),
] {
    let command = PaintCommand(kind: .path, payloadOffset: offset, payloadLength: length)
    precondition(!command.hasValidPayloadRange(count: blob.count))
    precondition(PaintPayload.decode(blob, offset: offset, length: length) == nil)
}
for index in [0, 4, 8, 12] {
    var invalid = [UInt8](repeating: 0, count: 16)
    for byte in index..<(index + 4) { invalid[byte] = 255 }
    precondition(PaintPayload.decode(invalid, offset: 0, length: 16) == nil)
}
for verb in [PaintPathVerb.close.rawValue, PaintPathVerb.arc.rawValue, 255] {
    var invalid = blob
    invalid[Int(slice.offset) + PaintPayload.headerByteCount] = verb
    precondition(PaintPayload.decode(invalid, offset: slice.offset, length: slice.length) == nil)
}
print("rejected malformed ranges, counts and paths")
