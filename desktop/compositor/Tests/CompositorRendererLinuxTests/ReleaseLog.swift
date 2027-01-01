internal import BitmeadowSynchronization

/// Records what was released, in order. The renderer and a display each let
/// go on a thread of their own.
final class ReleaseLog: Sendable {
    private let names = Lock<[String]>([])
    var released: [String] { names.withLock { $0 } }

    func handler(_ name: String) -> @Sendable () -> Void {
        { [self] in names.withLock { $0.append(name) } }
    }
}
