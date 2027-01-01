import Dispatch
import Foundation
import Glibc
import DesktopControlClient
import ControlProtocol
import ControlTransport
import BitmeadowPresentation
import IPCTransport
import BitmeadowSessionProtocol

private enum FixtureFailure: Error {
    case missingDirectory
    case malformedDescriptor
}

private func writeText(_ value: String, to path: String) throws {
    try Data(value.utf8).write(
        to: URL(fileURLWithPath: path),
        options: .atomic)
}

private func waitForFile(_ path: String) {
    while unsafe access(path, F_OK) != 0 { usleep(10_000) }
}

private func descriptor(
    following argument: String,
    in arguments: [String]
) throws -> Int32 {
    guard let index = arguments.firstIndex(of: argument),
        arguments.indices.contains(index + 1),
        let value = Int32(arguments[index + 1])
    else { throw FixtureFailure.malformedDescriptor }
    return value
}

private func run() throws -> Int32 {
    guard
        let directoryValue = unsafe getenv(
            "BITMEADOW_SESSION_FIXTURE_DIRECTORY")
    else { throw FixtureFailure.missingDirectory }
    let directory = unsafe String(cString: directoryValue)
    let role = try SessionProcessRole.inherited()
    let roleName = role == .compositor ? "compositor" : "shell"
    if CommandLine.arguments.contains(SessionConfiguration.clearDisplayColorArgument) {
        _ = try SessionConfiguration.inherited()
        try writeText("cleared", to: directory + "/display-color")
        return 0
    }
    let waylandDisplay =
        unsafe getenv("WAYLAND_DISPLAY").map {
            unsafe String(cString: $0)
        } ?? "<missing>"
    try writeText(
        waylandDisplay,
        to: directory + "/\(roleName)-wayland-display")
    let modeName =
        "BITMEADOW_SESSION_FIXTURE_"
        + roleName.uppercased() + "_MODE"
    let mode: String
    if let modeValue = unsafe getenv(modeName) {
        mode = unsafe String(cString: modeValue)
    } else {
        mode = "ready-wait"
    }
    let exitedOnceMarker = directory + "/\(roleName)-exited-once"
    if mode == "exit-after-session-ready-once-with-restart-delay",
        unsafe access(exitedOnceMarker, F_OK) == 0
    {
        usleep(250_000)
    }

    let configuration = try SessionConfiguration.inherited()
    let shellPolicyChannel: ShellPolicyChannel?
    let shellAttachmentChannel: ShellPolicyAttachmentChannel?
    let shellWaylandDescriptor: Int32?
    switch role {
    case .compositor:
        shellPolicyChannel = nil
        shellWaylandDescriptor = nil
        shellAttachmentChannel =
            try ShellPolicyAttachmentChannel.inherited()
        guard shellAttachmentChannel != nil else {
            throw FixtureFailure.malformedDescriptor
        }
    case .shell:
        shellPolicyChannel = try ShellPolicyChannel.inherited()
        shellAttachmentChannel = nil
        shellWaylandDescriptor = try ShellWaylandConnection.inherited()
        guard shellPolicyChannel != nil, shellWaylandDescriptor != nil else {
            throw FixtureFailure.malformedDescriptor
        }
        try writeText(
            "valid",
            to: directory + "/shell-policy-endpoint-\(getpid())")
    case .supervisor:
        throw ConfigurationChannelFailure.unexpectedPublication
    }
    defer {
        _ = shellPolicyChannel
        _ = shellAttachmentChannel
        if let shellWaylandDescriptor {
            _ = close(shellWaylandDescriptor)
        }
    }
    guard
        let configurationChannel =
            try ConfigurationClientChannel.inherited()
    else { throw FixtureFailure.malformedDescriptor }
    try configurationChannel.send(
        .subscribe(
            as: role == .compositor ? .shell : .renderServer))
    guard try configurationChannel.receive().kind == .rejected else {
        throw ConfigurationChannelFailure.unexpectedPublication
    }
    let publication = try configurationChannel.subscribe(
        as: role == .compositor ? .renderServer : .shell)
    switch role {
    case .compositor:
        guard case .some = publication.renderServerConfiguration else {
            throw ConfigurationChannelFailure.unexpectedPublication
        }
    case .shell:
        guard case .some = publication.shellConfiguration else {
            throw ConfigurationChannelFailure.unexpectedPublication
        }
    case .supervisor:
        throw ConfigurationChannelFailure.unexpectedPublication
    }
    try configurationChannel.acknowledge(publication)
    if role == .compositor {
        let controlChannel = try CompositorControlChannel.inherited()
        try controlChannel.send(
            CompositorControlOutbound.ready(
                version: "fixture-render-server 1",
                appliedConfigurationGeneration: publication.generation.rawValue))
        let binds = ControlBindingSnapshot(
            binds: publication.renderServerConfiguration?.binds ?? [],
            appliedConfigurationGeneration: publication.generation.rawValue)
        let generation = publication.generation.rawValue
        let startsLocked = CommandLine.arguments.contains(
            SessionConfiguration.sessionLockedArgument)
        try writeText(startsLocked ? "locked" : "unlocked", to: directory + "/compositor-lock")
        if mode == "lock-and-exit-once", unsafe access(exitedOnceMarker, F_OK) != 0 {
            let reporter = try SessionReadinessReporter.inherited(role: role)
            try reporter?.report(.compositorReady)
            waitForFile(directory + "/shell-ready")
            try writeText("exited", to: exitedOnceMarker)
            // More than the supervisor reads in one turn, with the lock last.
            for _ in 0..<64 {
                try controlChannel.send(
                    CompositorControlOutbound.configurationApplied(generation: generation))
            }
            try controlChannel.send(CompositorControlOutbound.sessionLocked(true))
            return 72
        }
        DispatchQueue.global().async {
            serveFixtureControl(controlChannel, binds: binds, generation: generation)
        }
    }
    try writeText(
        String(describing: configuration),
        to: directory + "/\(roleName)-configuration")
    // Relaunch checks read the PID as soon as the new live generation
    // appears. Publish the child's identity before that marker.
    try writeText(
        String(getpid()),
        to: directory + "/\(roleName)-pid")
    try writeText(
        "\(publication.epoch.high):\(publication.epoch.low):"
            + "\(publication.generation.rawValue)",
        to: directory + "/\(roleName)-live-configuration")

    if mode == "wait-before-ready" {
        waitForFile(directory + "/release-\(roleName)")
    }
    if mode == "exit-before-ready" { return 71 }
    if mode == "missing-readiness" { return 0 }
    if mode == "malformed-readiness" {
        let readinessDescriptor = try descriptor(
            following: SessionReadinessReporter.descriptorArgument,
            in: CommandLine.arguments)
        var bytes = [UInt8](repeating: 0xa5, count: 12)
        _ = unsafe write(readinessDescriptor, &bytes, bytes.count)
        _ = close(readinessDescriptor)
        return 0
    }

    // A compositor owns the session's Wayland socket before it reports
    // readiness; the shell checks the environment the session gave it.
    let waylandSocket = (unsafe String(cString: getenv("XDG_RUNTIME_DIR")!)) + "/" + waylandDisplay
    if role == .compositor { _ = unsafe unlink(waylandSocket) }
    let waylandListener = role == .compositor ? try PacketListener(path: waylandSocket) : nil
    defer { _ = waylandListener }
    if role == .shell, let command = unsafe getenv("BITMEADOW_SESSION_FIXTURE_COMMAND") {
        let validation = Process()
        validation.executableURL = URL(fileURLWithPath: unsafe String(cString: command))
        validation.arguments = ["session", "--validate"]
        let output = Pipe()
        validation.standardOutput = output
        validation.standardError = output
        try validation.run()
        validation.waitUntilExit()
        let text = String(
            decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        try writeText(
            "status \(validation.terminationStatus)\n\(text)",
            to: directory + "/shell-session-validation")
    }

    let reporter = try SessionReadinessReporter.inherited(role: role)
    try reporter?.report(
        role == .compositor ? .compositorReady : .shellReady)
    try writeText("ready", to: directory + "/\(roleName)-ready")
    // Record every later publication: a snapshot replaces the live
    // configuration and is acknowledged, and diagnostics name the generation
    // they leave in force.
    let subscription = dup(configurationChannel.fileDescriptor)
    DispatchQueue.global().async {
        let configurationChannel = ConfigurationClientChannel(descriptor: subscription)
        while true {
            guard let next = try? configurationChannel.receive() else { return }
            let identity =
                "\(next.epoch.high):\(next.epoch.low):\(next.generation.rawValue)"
            switch next.kind {
            case .snapshot:
                try? configurationChannel.send(
                    .acknowledge(epoch: next.epoch, generation: next.generation))
                try? writeText(identity, to: directory + "/\(roleName)-live-configuration")
            case .diagnostics:
                try? writeText(
                    identity + ":\(next.diagnostics.count)",
                    to: directory + "/\(roleName)-configuration-diagnostics")
            default:
                break
            }
        }
    }
    if let shellAttachmentChannel {
        DispatchQueue.global().async {
            var attachmentCount = 0
            var activeAttachment: ShellSessionAttachment?
            while true {
                do {
                    activeAttachment =
                        try shellAttachmentChannel.receive()
                    attachmentCount += 1
                    try writeText(
                        String(attachmentCount),
                        to: directory + "/shell-attachment-count")
                    _ = activeAttachment
                } catch {
                    return
                }
            }
        }
    }

    if mode == "elevated-replace" {
        let capability = try descriptor(
            following:
                ControlSocket.elevatedCapabilityDescriptorArgument,
            in: CommandLine.arguments)
        let runtimeDirectory =
            unsafe getenv("XDG_RUNTIME_DIR").map {
                unsafe String(cString: $0)
            } ?? directory
        let socket = runtimeDirectory + "/control.sock"
        let response = try ControlClient(path: socket).send(
            .replaceConfiguration("{}"),
            capabilityDescriptor: capability)
        try writeText(
            response == .completed ? "completed" : "\(response)",
            to: directory + "/elevated-replace-result")
    }

    if mode == "exit-after-peer-ready" {
        let peer = role == .compositor ? "shell" : "compositor"
        waitForFile(directory + "/\(peer)-ready")
        return role == .compositor ? 72 : 73
    }
    if mode == "quit-after-peer-ready" {
        waitForFile(directory + "/shell-ready")
        return SessionChildExit.sessionEnded
    }
    if mode == "exit-after-ready" {
        return role == .compositor ? 72 : 73
    }
    if mode == "exit-after-session-ready-once"
        || mode == "exit-after-session-ready-once-with-restart-delay"
    {
        let peer = role == .compositor ? "shell" : "compositor"
        waitForFile(directory + "/\(peer)-ready")
        if unsafe access(exitedOnceMarker, F_OK) != 0 {
            try writeText("exited", to: exitedOnceMarker)
            return role == .compositor ? 72 : 73
        }
        try writeText("restarted", to: directory + "/\(roleName)-restarted")
    }
    while true { pause() }
}

do {
    exit(try run())
} catch {
    let line = "bitmeadow-session-fixture: \(error)\n"
    _ = line.withCString {
        unsafe write(STDERR_FILENO, $0, strlen($0))
    }
    exit(70)
}

/// The fixture compositor's end of the control channel: one fixed window and
/// output, a 2x1 capture, and, while watched, the window's mapping followed by
/// frames as fast as the session takes them.
private func serveFixtureControl(
    _ channel: CompositorControlChannel, binds: ControlBindingSnapshot, generation: UInt64
) {
    let output = OutputID(rawValue: 1)
    let window = ControlWindow(
        id: 7, appId: "fixture.window", title: "Fixture", processId: getpid(),
        frame: ControlRect(x: 10, y: 20, width: 300, height: 200), output: output,
        workspace: 1, focused: true, minimized: false, maximized: false, fullscreen: false,
        animating: false)
    let watching = FixtureWatch()
    let sendLock = NSLock()
    @Sendable func send(_ message: CompositorControlOutbound, descriptors: [Int32] = []) {
        sendLock.withLock {
            do {
                try channel.send(message, descriptors: descriptors)
            } catch {
                fixtureError("fixture owner send failed: \(error)")
            }
        }
    }
    while true {
        let message: CompositorControlInbound
        do {
            message = try channel.receive(CompositorControlInbound.self).value
        } catch {
            fixtureError("fixture owner receive failed: \(error)")
            return
        }
        switch message {
        case .stopRecording:
            continue
        case .subscribe(let watch):
            let started = watching.replace(with: watch) == nil && watch != nil
            send(.subscribed(watch))
            guard started else { continue }
            DispatchQueue.global().async {
                send(.events([ControlEvent(kind: .windowMapped, window: window, output: output)]))
                var sequence: UInt64 = 0
                while let watch = watching.current, watch.framesPerSecond > 0 {
                    var events: [ControlEvent] = []
                    for _ in 0..<64 {
                        sequence += 1
                        events.append(
                            ControlEvent(
                                kind: .framePresented, output: output,
                                presentation: ControlPresentation(
                                    output: output, sequence: sequence,
                                    presentationNanoseconds: sequence * 1_000_000_000)))
                    }
                    send(.events(events))
                }
            }
        case .request(let id, let request):
            switch request {
            case .outputs:
                send(
                    .response(
                        id: id,
                        .outputs(
                            ControlOutputSnapshot(
                                outputs: [
                                    ControlOutput(
                                        id: output, name: "fixture-output", width: 1920,
                                        height: 1080,
                                        refreshMillihertz: 60_000, scale: 1, x: 0, y: 0,
                                        enabled: true,
                                        mode: ControlOutputMode(
                                            width: 1920, height: 1080,
                                            refreshMillihertz: 60_000))
                                ],
                                appliedConfigurationGeneration: generation))))
            case .binds:
                send(.response(id: id, .binds(binds)))
            case .windows:
                send(.response(id: id, .windows([window])))
            case .frames:
                send(
                    .response(
                        id: id,
                        .frames([
                            ControlOutputFrames(
                                output: output, name: "fixture-output",
                                latest: ControlPresentation(
                                    output: output, sequence: 3, presentationNanoseconds: 50_000_000
                                ),
                                refreshNanoseconds: 16_666_667, variableRefresh: false,
                                directScanout: false, repaintWakes: 4, presentedFrames: 3,
                                missedDeadlines: 0, unchangedFrames: 1, compiledPipelines: 0)
                        ])))
            case .capture(let capture):
                guard capture.output == output else {
                    send(
                        .response(
                            id: id,
                            .error(
                                ControlFailure(code: .rejected, message: "no such output"))))
                    continue
                }
                // One red and one blue pixel, stored B, G, R, A.
                let pixels: [UInt8] = [0, 0, 255, 255, 255, 0, 0, 255]
                var template = Array("/tmp/bitmeadow-fixture-capture-XXXXXX".utf8CString)
                let memory = template.withUnsafeMutableBufferPointer {
                    unsafe mkstemp($0.baseAddress!)
                }
                _ = template.withUnsafeBufferPointer { unsafe unlink($0.baseAddress!) }
                _ = pixels.withUnsafeBytes { unsafe write(memory, $0.baseAddress, $0.count) }
                send(
                    .response(
                        id: id,
                        .capture(
                            ControlCapture(
                                output: output, source: capture.source, width: 2, height: 1,
                                stride: 8,
                                format: capture.source == .composited ? "ARGB8888" : "XRGB8888"))),
                    descriptors: [memory])
                close(memory)
            case .record(let record):
                // Frames 1, 2, and 4 of a 2×2 output, each one color, into
                // the first slots: the recording lost frame 3.
                let recording = ControlRecording(
                    output: output, width: 2, height: 2, stride: 8, slots: record.slots)
                guard let (ring, memory) = ControlRecordingRing.create(recording) else {
                    fixtureError("fixture could not make a recording ring")
                    continue
                }
                send(.response(id: id, .recording(recording)), descriptors: [memory])
                for (slot, frame) in [(UInt32(0), UInt64(1)), (1, 2), (2, 4)] {
                    ring.claim(slot)
                    let pixels = [UInt8](repeating: UInt8(frame * 10), count: 16)
                    _ = pixels.withUnsafeBytes {
                        unsafe pwrite(
                            memory, $0.baseAddress, 16, off_t(ring.offset(ofSlot: slot)))
                    }
                    send(
                        .recordedFrame(
                            id: id,
                            ControlRecordedFrame(
                                slot: slot, frame: frame,
                                presentation: ControlPresentation(
                                    output: output, sequence: frame,
                                    presentationNanoseconds: frame * 8_333_333),
                                directScanout: false)))
                }
                close(memory)
            case .action:
                send(.response(id: id, .completed))
            case .activateWindow(let requested):
                send(
                    .response(
                        id: id,
                        requested == window.id
                            ? .completed
                            : .error(
                                ControlFailure(
                                    code: .rejected, message: "no window \(requested)"))))
            default:
                send(
                    .response(
                        id: id,
                        .error(
                            ControlFailure(
                                code: .invalidRequest, message: "fixture does not answer"))))
            }
        }
    }
}

private func fixtureError(_ message: String) {
    _ = (message + "\n").withCString {
        unsafe write(STDERR_FILENO, $0, strlen($0))
    }
}

/// What the session's watchers want, shared with the thread that sends frames.
private final class FixtureWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var watch: ControlWatch?

    var current: ControlWatch? { lock.withLock { watch } }

    /// Set the watch, returning the previous one.
    func replace(with new: ControlWatch?) -> ControlWatch? {
        lock.withLock {
            defer { watch = new }
            return watch
        }
    }
}
