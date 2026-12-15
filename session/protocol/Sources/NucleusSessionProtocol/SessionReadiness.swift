import Glibc
internal import NucleusIPCTransport
public import NucleusSessionMessages

/// The one-shot child side of the supervisor readiness pipe.
public final class SessionReadinessReporter {
    public static let descriptorArgument = "--nucleus-session-readiness-fd"

    private let role: SessionProcessRole
    private var descriptor: Int32

    public static func inherited(
        role: SessionProcessRole,
        arguments: [String] = CommandLine.arguments
    ) throws -> SessionReadinessReporter? {
        let indices = arguments.indices.filter {
            arguments[$0] == descriptorArgument
        }
        guard !indices.isEmpty else {
            return nil
        }
        guard try SessionProcessRole.inherited(arguments: arguments) == role
        else { throw SessionReadinessFailure.invalidRole }
        guard indices.count == 1, let index = indices.first else {
            throw SessionReadinessFailure.invalidDescriptor("<duplicate>")
        }
        guard
            arguments.indices.contains(index + 1),
            let descriptor = Int32(arguments[index + 1]),
            descriptor >= 3
        else {
            let value =
                arguments.indices.contains(index + 1)
                ? arguments[index + 1]
                : "<missing>"
            throw SessionReadinessFailure.invalidDescriptor(value)
        }
        return SessionReadinessReporter(role: role, descriptor: descriptor)
    }

    public init(role: SessionProcessRole, descriptor: Int32) {
        precondition(descriptor >= 0)
        self.role = role
        self.descriptor = descriptor
    }

    /// Report `milestone`, once. A compositor reports
    /// ``SessionMilestone/compositorReady`` with
    /// ``reportCompositorReady(x11Display:)``; reported here, it serves no
    /// X11 display.
    public func report(_ milestone: SessionMilestone) throws {
        try send(milestone, detail: milestone == .compositorReady ? -1 : 0)
    }

    /// Report that the compositor presented its first frame, serving the X11
    /// display numbered `x11Display`, or none when it is nil.
    public func reportCompositorReady(x11Display: Int32?) throws {
        try send(.compositorReady, detail: x11Display.map { max($0, 0) } ?? -1)
    }

    private func send(_ milestone: SessionMilestone, detail: Int32) throws {
        guard descriptor >= 0 else {
            throw SessionReadinessFailure.alreadyReported
        }
        let message = SessionReadinessMessage(
            role: role,
            milestone: milestone,
            detail: detail)
        do {
            try SessionChannel.send(message.encoded, to: descriptor)
        } catch let error as IPCTransportError {
            _ = close(descriptor)
            descriptor = -1
            throw SessionReadinessFailure.transportFailed(
                String(describing: error))
        }
        _ = close(descriptor)
        descriptor = -1
    }

    deinit {
        if descriptor >= 0 { _ = close(descriptor) }
    }
}
