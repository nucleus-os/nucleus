import Swift

public let rootContextId: Swift.UInt32 = 1
public let shellOverlayContextId: Swift.UInt32 = 62

public enum ContextIDError: Error, Sendable, Equatable {
    case outOfMemory
    case contextIDExhausted
}

public protocol ContextIDAllocator: AnyObject, Sendable {
    func reserve() throws(ContextIDError) -> UInt32
    func release(_ id: UInt32)
}
