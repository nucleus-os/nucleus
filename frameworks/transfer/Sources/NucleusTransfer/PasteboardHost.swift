@MainActor
public protocol PasteboardHost: AnyObject {
    var availableTypes: [String] { get }
    func read(type: String) -> [UInt8]?
    func write(type: String, bytes: [UInt8])
    func clear()
}
