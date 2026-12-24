// What a selection's transfer decides without an X connection: how MIME types
// and X targets name each other, and how content crosses a property in
// pieces. `XwaylandSelectionTransfers` carries these decisions out.

/// How a selection's MIME types appear to X clients as targets, and an X
/// owner's targets to Wayland clients as MIME types.
enum XwaylandSelectionTargets {
    static let utf8Text = "text/plain;charset=utf-8"
    static let plainText = "text/plain"

    /// The targets X clients may ask for to receive `mimeType`: its own name,
    /// which is all that drag and drop knows, and the one X had for it before.
    static func targetNames(forMIMEType mimeType: String) -> [String] {
        switch mimeType {
        case utf8Text: [mimeType, "UTF8_STRING"]
        case plainText: [mimeType, "TEXT"]
        // Asked for, these have the owner do something. A toolkit that also
        // speaks X may list them to Wayland clients too.
        case "DELETE", "INSERT_PROPERTY", "INSERT_SELECTION", "MULTIPLE", "SAVE_TARGETS",
            "TARGETS", "TIMESTAMP":
            []
        default: [mimeType]
        }
    }

    /// The MIME types a request for the target `name` can be served from,
    /// best first: a source that offers the target's own name as a type, as
    /// toolkits that also speak X do, serves it when it offers no MIME type.
    static func mimeTypes(servingTarget name: String) -> [String] {
        switch name {
        case "UTF8_STRING": [utf8Text, name]
        case "TEXT": [plainText, name]
        default: [name]
        }
    }

    /// The MIME type an X owner's target `name` is offered to Wayland clients
    /// as, or nil for a target that names no content type (`TARGETS`,
    /// `TIMESTAMP`, `MULTIPLE`, an encoding Wayland clients do not ask for).
    static func mimeType(offeredForTarget name: String) -> String? {
        switch name {
        case "UTF8_STRING": utf8Text
        case "TEXT": plainText
        default: name.contains("/") ? name : nil
        }
    }
}

/// A Wayland source's content on its way into an X requestor's property.
///
/// Content that fits one piece is written whole. Anything longer goes by
/// ICCCM's incremental transfer: a header, then one piece each time the
/// requestor deletes the property, ended by an empty piece. The buffer never
/// holds more than one piece, so a requestor that stops taking them stops the
/// source's pipe from being read.
struct XwaylandOutgoingContent {
    enum Step: Equatable {
        /// Nothing to write until more content arrives or the requestor
        /// takes what the property holds.
        case wait
        /// The whole content: write it, announce the conversion, and finish.
        case whole([UInt8])
        /// More than one piece: write the incremental header and announce
        /// the conversion.
        case beginIncrement
        /// The next piece. An empty one is the last: the transfer finishes.
        case piece([UInt8])
    }

    let pieceBytes: Int
    private var buffer: [UInt8] = []
    private var ended = false
    private(set) var isIncremental = false
    /// The requestor has not yet deleted what the property holds.
    private var propertyHeld = false
    private var finished = false

    init(pieceBytes: Int) {
        self.pieceBytes = pieceBytes
        buffer.reserveCapacity(pieceBytes)
    }

    /// How many more bytes the buffer takes, zero once the source ended.
    var capacity: Int { ended ? 0 : pieceBytes - buffer.count }

    mutating func append(_ bytes: some Collection<UInt8>) {
        precondition(bytes.count <= capacity)
        buffer.append(contentsOf: bytes)
    }

    /// The source closed its end of the pipe.
    mutating func end() { ended = true }

    /// The requestor deleted the property: it took the piece.
    mutating func propertyTaken() { propertyHeld = false }

    mutating func next() -> Step {
        guard !finished else { return .wait }
        if !isIncremental {
            if ended {
                finished = true
                return .whole(buffer)
            }
            guard buffer.count == pieceBytes else { return .wait }
            isIncremental = true
            propertyHeld = true
            return .beginIncrement
        }
        guard !propertyHeld, !buffer.isEmpty || ended else { return .wait }
        let piece = buffer
        buffer.removeAll(keepingCapacity: true)
        propertyHeld = true
        finished = piece.isEmpty
        return .piece(piece)
    }
}

/// An X owner's content on its way out of a property into a Wayland
/// receiver's pipe.
///
/// The property is read a piece at a time, each only once the last was
/// written to the pipe. An owner with more than one request's worth sends
/// incrementally: the property first holds a header, and deleting it asks for
/// the next value until an empty one ends the transfer.
struct XwaylandIncomingContent {
    enum Step: Equatable {
        /// Nothing to read until the owner writes the property.
        case wait
        /// Read the property from `offsetWords`, a piece long.
        case read(offsetWords: UInt32)
        /// Delete the property, then go on.
        case delete
        /// Everything was delivered.
        case finish
    }

    let pieceWords: UInt32
    private(set) var isIncremental = false
    /// The property holds a value not yet read to its end.
    private var valueReady = false
    private var offsetWords: UInt32 = 0
    private var deletePending = false
    private var ended = false

    init(pieceWords: UInt32) { self.pieceWords = pieceWords }

    /// The owner announced the conversion, or wrote the next incremental
    /// value.
    mutating func valueWritten() {
        valueReady = true
        offsetWords = 0
    }

    /// What to do once everything read so far is in the pipe.
    mutating func next() -> Step {
        if deletePending {
            deletePending = false
            return .delete
        }
        if ended { return .finish }
        return valueReady ? .read(offsetWords: offsetWords) : .wait
    }

    /// A read returned `byteCount` bytes with `bytesAfter` left, of the
    /// incremental header's type when `isHeader`. True when the bytes are
    /// content to deliver.
    mutating func read(byteCount: Int, bytesAfter: UInt32, isHeader: Bool) -> Bool {
        if isHeader, !isIncremental, offsetWords == 0 {
            // The header is not content: deleting it starts the pieces.
            isIncremental = true
            valueReady = false
            deletePending = true
            return false
        }
        if bytesAfter != 0 {
            offsetWords += pieceWords
            return true
        }
        valueReady = false
        deletePending = true
        if isIncremental {
            ended = offsetWords == 0 && byteCount == 0
        } else {
            ended = true
        }
        return byteCount != 0
    }
}
