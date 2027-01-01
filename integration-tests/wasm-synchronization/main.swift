import BitmeadowSynchronization

enum Stop: Error { case cancelled }

let state = Lock(0)
state.withLock { value in
    value += 1
    let nested: Void? = state.withLockIfAvailable { $0 += 100 }
    precondition(nested == nil)
}
do {
    _ = try state.withLockIfAvailable { value -> Int in
        value += 1
        throw Stop.cancelled
    }
    preconditionFailure("missing cancellation")
} catch Stop.cancelled {}
let result = state.withLockIfAvailable { $0 }
precondition(result == 2)
print("released", result ?? -1)
