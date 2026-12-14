import NucleusInput

private protocol KeySource {
    var key: PhysicalKey { get }
}

private final class Owner: KeySource {
    let key: PhysicalKey
    init(_ value: UInt32) { key = PhysicalKey(rawValue: value) }
}

private enum LookupError: Error {
    case wrongType
}

@inline(never)
private func erase<T>(_ value: T) -> Any { value }

@inline(never)
private func lookup(_ value: Any) throws -> PhysicalKey {
    guard let source = value as? any KeySource else { throw LookupError.wrongType }
    return source.key
}

@main
struct CoreBehavior {
    static func main() {
        weak var witness: Owner?
        do {
            let owner = Owner(100)
            witness = owner
            let payload = erase(owner)
            precondition(witness != nil)
            let key = try! lookup(payload)
            precondition(key == .letterA)
        }
        precondition(witness == nil)
        do {
            _ = try lookup(erase("wrong type"))
            preconditionFailure("Invalid cast succeeded")
        } catch LookupError.wrongType {
            print("Core behavior ok")
        } catch {
            preconditionFailure("Unexpected error")
        }
    }
}
