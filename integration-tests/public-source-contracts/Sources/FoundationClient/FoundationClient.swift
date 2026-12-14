import NucleusFoundation

/// Checks the size and encodes one point through the Foundation facade.
public func makePointPayload() -> [UInt8]? {
    let header = PaintPayloadHeader(verbCount: 1, pointCount: 2)
    var blob: [UInt8] = []
    guard let count = PaintPayload.byteCount(for: header),
        let slice = PaintPayload.append(to: &blob, verbs: [.move], points: [1, 2]),
        slice.length == count
    else { return nil }
    return blob
}

public func makeFoundationValues() -> (Color, Rect) {
    (
        Color(0.25, 0.5, 0.75, 1),
        Rect(origin: Point(x: 2, y: 3), size: Size(width: 40, height: 20))
    )
}
