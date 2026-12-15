import ResourceOwnership
import Testing

private final class Record {
    var events: [String] = []
}

private enum Token: HandleKind {
    static func release(_ handle: Record) {
        handle.events.append("released")
    }
}

private enum Failure: Error { case cancelled }

private func prepare(_ record: Record, fail: Bool) throws -> OwnedHandle<Token> {
    let owner = OwnedHandle<Token>(adopting: record)
    try owner.withHandle { handle in
        handle.events.append("borrowed")
        defer { handle.events.append("returned") }
        if fail { throw Failure.cancelled }
    }
    return owner
}

@Test func disposeAfterTransfer() throws {
    let record = Record()
    let owner = try prepare(record, fail: false)
    let next = OwnedHandle<Token>(adopting: owner.take())
    #expect(record.events == ["borrowed", "returned"])
    next.dispose()
    #expect(record.events == ["borrowed", "returned", "released"])
}

@Test func partialAcquisitionReleasesAfterBorrow() throws {
    let record = Record()
    do {
        let owner = try prepare(record, fail: true)
        owner.dispose()
        Issue.record("cancelled preparation succeeded")
    } catch Failure.cancelled {}
    #expect(record.events == ["borrowed", "returned", "released"])
}
