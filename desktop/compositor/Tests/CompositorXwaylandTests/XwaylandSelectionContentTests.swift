import Testing

@testable import CompositorXwayland

/// An outgoing transfer an expectation can advance: an expectation's own
/// operands cannot be mutated, and each step changes the transfer.
private final class Outgoing {
    private var content: XwaylandOutgoingContent
    init(pieceBytes: Int) { content = XwaylandOutgoingContent(pieceBytes: pieceBytes) }
    var capacity: Int { content.capacity }
    var isIncremental: Bool { content.isIncremental }
    func append(_ bytes: [UInt8]) { content.append(bytes) }
    func end() { content.end() }
    func propertyTaken() { content.propertyTaken() }
    func next() -> XwaylandOutgoingContent.Step { content.next() }
}

/// An incoming transfer an expectation can advance.
private final class Incoming {
    private var content: XwaylandIncomingContent
    init(pieceWords: UInt32) { content = XwaylandIncomingContent(pieceWords: pieceWords) }
    var isIncremental: Bool { content.isIncremental }
    func valueWritten() { content.valueWritten() }
    func next() -> XwaylandIncomingContent.Step { content.next() }
    func read(byteCount: Int, bytesAfter: UInt32, isHeader: Bool) -> Bool {
        content.read(byteCount: byteCount, bytesAfter: bytesAfter, isHeader: isHeader)
    }
}

/// What the clipboard bridge decides without an X connection.
@Suite struct XwaylandSelectionContentTests {
    /// UTF-8 text and plain text also go by X's older targets; every other
    /// type has only its own name in both directions.
    @Test func textTypesGoByTheirXTargetsToo() {
        typealias Targets = XwaylandSelectionTargets
        #expect(
            Targets.targetNames(forMIMEType: "text/plain;charset=utf-8")
                == ["text/plain;charset=utf-8", "UTF8_STRING"])
        #expect(Targets.targetNames(forMIMEType: "text/plain") == ["text/plain", "TEXT"])
        #expect(Targets.targetNames(forMIMEType: "image/png") == ["image/png"])
        // A command to the owner is no content.
        #expect(Targets.targetNames(forMIMEType: "DELETE").isEmpty)

        #expect(Targets.mimeType(offeredForTarget: "UTF8_STRING") == "text/plain;charset=utf-8")
        #expect(Targets.mimeType(offeredForTarget: "TEXT") == "text/plain")
        #expect(Targets.mimeType(offeredForTarget: "text/html") == "text/html")
        // Targets that name no content type are not offered.
        for name in ["TARGETS", "TIMESTAMP", "MULTIPLE", "COMPOUND_TEXT", "STRING"] {
            #expect(Targets.mimeType(offeredForTarget: name) == nil)
        }

        // A source that offers the target's own name, and no MIME type,
        // still serves it.
        #expect(
            Targets.mimeTypes(servingTarget: "UTF8_STRING")
                == ["text/plain;charset=utf-8", "UTF8_STRING"])
        #expect(Targets.mimeTypes(servingTarget: "image/png") == ["image/png"])
    }

    /// Content shorter than a piece waits for the source to finish and is
    /// written whole.
    @Test func shortContentIsWrittenWholeOnceTheSourceEnds() {
        let content = Outgoing(pieceBytes: 8)
        #expect(content.next() == .wait)
        content.append([1, 2, 3])
        #expect(content.next() == .wait)
        content.end()
        #expect(content.capacity == 0)
        #expect(content.next() == .whole([1, 2, 3]))
        #expect(!content.isIncremental)
        #expect(content.next() == .wait)
    }

    /// An empty selection is an empty property, not a refusal.
    @Test func anEmptySourceIsWrittenWhole() {
        let content = Outgoing(pieceBytes: 8)
        content.end()
        #expect(content.next() == .whole([]))
    }

    /// Content that fills a piece goes incrementally: a header, then one
    /// piece each time the requestor takes the last, ended by an empty one.
    /// The buffer takes no more than a piece while the requestor holds one.
    @Test func longContentGoesAPieceAtATimeAsTheRequestorTakesThem() {
        let content = Outgoing(pieceBytes: 4)
        content.append([1, 2, 3, 4])
        #expect(content.capacity == 0)
        #expect(content.next() == .beginIncrement)
        #expect(content.isIncremental)
        // The requestor has not taken the header: nothing more is written,
        // and nothing more is read from the source.
        #expect(content.next() == .wait)
        #expect(content.capacity == 0)

        content.propertyTaken()
        #expect(content.next() == .piece([1, 2, 3, 4]))
        #expect(content.capacity == 4)
        content.append([5, 6])
        #expect(content.next() == .wait)

        content.propertyTaken()
        #expect(content.next() == .piece([5, 6]))
        // Taken, with the source still open and nothing new: wait for either.
        content.propertyTaken()
        #expect(content.next() == .wait)
        content.end()
        #expect(content.next() == .piece([]))
        #expect(content.next() == .wait)
    }

    /// A source that ends exactly on a piece boundary still ends with the
    /// empty piece.
    @Test func contentEndingOnAPieceBoundaryEndsWithAnEmptyPiece() {
        let content = Outgoing(pieceBytes: 2)
        content.append([1, 2])
        #expect(content.next() == .beginIncrement)
        content.end()
        content.propertyTaken()
        #expect(content.next() == .piece([1, 2]))
        content.propertyTaken()
        #expect(content.next() == .piece([]))
    }

    /// A value the owner writes whole is read a piece at a time from
    /// successive offsets, deleted, and the transfer finishes.
    @Test func aWholeValueIsReadInPiecesThenDeleted() {
        let content = Incoming(pieceWords: 2)
        #expect(content.next() == .wait)
        content.valueWritten()
        #expect(content.next() == .read(offsetWords: 0))
        #expect(content.read(byteCount: 8, bytesAfter: 5, isHeader: false))
        #expect(content.next() == .read(offsetWords: 2))
        #expect(content.read(byteCount: 5, bytesAfter: 0, isHeader: false))
        #expect(content.next() == .delete)
        #expect(content.next() == .finish)
        #expect(!content.isIncremental)
    }

    /// A conversion the owner answered with nothing delivers nothing and
    /// finishes.
    @Test func anEmptyValueFinishes() {
        let content = Incoming(pieceWords: 2)
        content.valueWritten()
        #expect(content.next() == .read(offsetWords: 0))
        #expect(!content.read(byteCount: 0, bytesAfter: 0, isHeader: false))
        #expect(content.next() == .delete)
        #expect(content.next() == .finish)
    }

    /// An incremental owner's header is not content. Deleting it asks for
    /// the first value, deleting each value asks for the next, and an empty
    /// value ends the transfer.
    @Test func anIncrementalOwnerIsAskedForEachValueUntilAnEmptyOne() {
        let content = Incoming(pieceWords: 2)
        content.valueWritten()
        #expect(content.next() == .read(offsetWords: 0))
        #expect(!content.read(byteCount: 4, bytesAfter: 0, isHeader: true))
        #expect(content.isIncremental)
        #expect(content.next() == .delete)
        #expect(content.next() == .wait)

        // A value longer than a piece is read from successive offsets.
        content.valueWritten()
        #expect(content.next() == .read(offsetWords: 0))
        #expect(content.read(byteCount: 8, bytesAfter: 3, isHeader: false))
        #expect(content.next() == .read(offsetWords: 2))
        #expect(content.read(byteCount: 3, bytesAfter: 0, isHeader: false))
        #expect(content.next() == .delete)
        #expect(content.next() == .wait)

        // The next value starts from the beginning again.
        content.valueWritten()
        #expect(content.next() == .read(offsetWords: 0))
        #expect(content.read(byteCount: 2, bytesAfter: 0, isHeader: false))
        #expect(content.next() == .delete)
        #expect(content.next() == .wait)

        content.valueWritten()
        #expect(content.next() == .read(offsetWords: 0))
        #expect(!content.read(byteCount: 0, bytesAfter: 0, isHeader: false))
        #expect(content.next() == .delete)
        #expect(content.next() == .finish)
    }
}
