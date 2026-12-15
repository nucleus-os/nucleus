import Swift

package let rootContextId: Swift.UInt32 = 1
package let shellOverlayContextId: Swift.UInt32 = 62

package enum ContextIDError: Error, Sendable, Equatable {
    case outOfMemory
    case contextIDExhausted
}

package protocol ContextIDAllocator: AnyObject, Sendable {
    func reserve() throws(ContextIDError) -> UInt32
    func release(_ id: UInt32)
}
