/// An adapter defines the representation and sole release operation.
/// No sentinel bit pattern is reserved for failure or transfer.
package protocol HandleKind {
    associatedtype Handle
    static func release(_ handle: Handle)
}

/// One closing authority for a successfully acquired handle. Keep the
/// raw value inside the adapter and expose its domain-specific borrow.
package struct OwnedHandle<Kind: HandleKind>: ~Copyable {
    // Only the consuming transfer clears this slot. No live borrower
    // can observe it empty.
    private var handle: Kind.Handle?

    package init(adopting handle: Kind.Handle) {
        self.handle = handle
    }

    package borrowing func withHandle<Result: ~Copyable, Failure: Error>(
        _ body: (Kind.Handle) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try body(handle!)
    }

    /// Transfer the closing obligation to the recipient.
    package consuming func take() -> Kind.Handle {
        handle.take()!
    }

    /// Finish now, even when the host keeps the process alive.
    package consuming func dispose() {
        Kind.release(take())
    }

    deinit {
        if let handle { Kind.release(handle) }
    }
}

extension OwnedHandle: Sendable where Kind.Handle: Sendable {}
