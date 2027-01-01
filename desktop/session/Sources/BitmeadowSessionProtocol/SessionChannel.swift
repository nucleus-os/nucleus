@_exported public import BitmeadowSessionMessages
internal import IPCTransport

/// The packet channels a session's processes inherit from their supervisor.
///
/// A channel is a connected pair of sequenced-packet Unix sockets. Each
/// send is one packet and each receive returns one whole packet, so a
/// message needs no framing of its own. The functions work on raw file
/// descriptors, which is what a process receives across `exec`.
public enum SessionChannel {
    /// Creates a channel and returns its two ends.
    ///
    /// Both descriptors are close-on-exec, so a child process inherits an
    /// end only when the caller passes it on. The caller owns both and
    /// closes each.
    ///
    /// - Throws: When the kernel refuses the socket pair.
    public static func socketPair() throws -> (Int32, Int32) {
        let (first, second) = try PacketConnection.socketPair()
        return (
            first.takeFileDescriptor(),
            second.takeFileDescriptor()
        )
    }

    /// Sends `bytes` as one packet on `descriptor`, which the caller keeps.
    ///
    /// - Throws: When `bytes` is empty or longer than one mebibyte, and
    ///   when the send fails, as it does once the peer has closed its end.
    public static func send(
        _ bytes: some Collection<UInt8>,
        to descriptor: Int32
    ) throws {
        try PacketConnection(borrowing: descriptor).send(bytes)
    }

    /// Receives the next packet on `descriptor`, which the caller keeps,
    /// waiting for one unless the descriptor is nonblocking.
    ///
    /// `maximumBytes` must be positive.
    ///
    /// - Throws: When the packet is longer than `maximumBytes` or carries
    ///   file descriptors, either of which discards it; when the peer has
    ///   closed its end and no packet remains; and when the receive fails.
    public static func receive(
        from descriptor: Int32,
        maximumBytes: Int
    ) throws -> [UInt8] {
        try PacketConnection(borrowing: descriptor)
            .receive(maximumBytes: maximumBytes, maximumDescriptors: 0)
            .bytes
    }
}
