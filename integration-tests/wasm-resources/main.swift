import ResourceOwnership

final class Counter {
    var releases = 0
}

enum Token: HandleKind {
    static func release(_ handle: Counter) {
        handle.releases += 1
    }
}

enum Stop: Error { case cancelled }

func acquire(_ handle: Counter?) -> OwnedHandle<Token>? {
    guard let handle else { return nil }
    return OwnedHandle(adopting: handle)
}

func cancelled(_ owner: consuming OwnedHandle<Token>) throws {
    try owner.withHandle { handle in
        precondition(handle.releases == 1)
        throw Stop.cancelled
    }
}

func exercise() throws {
    let counter = Counter()
    if let unexpected = acquire(nil) {
        unexpected.dispose()
        preconditionFailure("failed acquisition created an owner")
    }
    guard let first = acquire(counter) else { preconditionFailure() }
    first.withHandle { handle in
        precondition(handle === counter)
    }
    let second = OwnedHandle<Token>(adopting: first.take())
    precondition(counter.releases == 0)
    second.dispose()
    precondition(counter.releases == 1)
    do {
        try cancelled(OwnedHandle(adopting: counter))
        preconditionFailure("missing cancellation")
    } catch Stop.cancelled {}
    precondition(counter.releases == 2)
    print("releases", counter.releases)
}

try exercise()
