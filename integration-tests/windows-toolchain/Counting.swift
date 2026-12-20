/// A Swift object C++ makes, changes and reads.
public final class Tally {
    public private(set) var sum = 0

    public init() {}

    public func add(_ number: Int32) {
        sum += Int(number)
    }
}
