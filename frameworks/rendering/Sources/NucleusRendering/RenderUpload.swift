public import NucleusGraphics

public struct SynchronizationToken: RawRepresentable, Hashable, Sendable {
    public var rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public enum RenderUploadKind: Sendable {
    case image
    case pixels
    case paintCommands
    case runtimeEffect
}

public struct RenderUpload: Sendable {
    public var bufferID: BufferID
    public var kind: RenderUploadKind
    public var bytes: [UInt8]

    public init(bufferID: BufferID, kind: RenderUploadKind, bytes: [UInt8]) {
        self.bufferID = bufferID
        self.kind = kind
        self.bytes = bytes
    }
}

public protocol RenderUploadSink: AnyObject, Sendable {
    func upload(
        _ upload: RenderUpload,
        release: @escaping @Sendable () -> Void
    )
}
