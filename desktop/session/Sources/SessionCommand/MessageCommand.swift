import ArgumentParser
import Foundation
import Glibc
import BitmeadowConfig
import DesktopControlClient
import ControlProtocol
import BitmeadowPresentation

// The `nucomp` command runs a session and controls the running one. `msg` is a
// thin client over the session's control socket. Native package managers own
// installation and removal of optional product capabilities.

@main
struct NucompCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "nucomp",
        abstract: "Run and control a Bitmeadow session.",
        subcommands: [Message.self, Session.self])
}

struct Message: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "msg",
        abstract: "Send a request to the compositor.",
        subcommands: [
            Version.self, Configuration.self, Reload.self, Outputs.self,
            Binds.self, Windows.self, Frames.self, Watch.self, Capture.self, Record.self,
            CloseWindow.self,
            MinimizeWindow.self, ActivateWindow.self, Workspace.self,
            MoveToWorkspace.self, Tile.self, Launch.self,
        ],
        defaultSubcommand: Version.self)
}

// MARK: - shared plumbing

/// Send one request and render its response, or exit non-zero with a message
/// on stderr. Kept in one place so every subcommand reports failure the same
/// way — a CLI whose errors vary by subcommand is one nobody can script.
private func perform(
    _ request: ControlRequest,
    render: (ControlResponse) throws -> Void = { defaultRender($0) }
) throws {
    let client = try sessionClient()
    let response: ControlResponse
    do {
        response = try client.send(request)
    } catch {
        throw ValidationError(error.message)
    }
    if case .error(let failure) = response {
        throw ValidationError(
            "compositor [\(failure.code.rawValue)]: \(failure.message)")
    }
    try render(response)
}

private func sessionClient() throws -> ControlClient {
    do {
        return try ControlClient()
    } catch {
        throw ValidationError(error.message)
    }
}

private func failure(_ failure: ControlFailure) -> ValidationError {
    ValidationError("compositor [\(failure.code.rawValue)]: \(failure.message)")
}

/// One JSON value on one line, keys sorted, for scripts.
private func printJSON(_ value: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

private func describe(_ rect: ControlRect) -> String {
    "\(format(rect.width))x\(format(rect.height))+\(format(rect.x))+\(format(rect.y))"
}

/// Whole numbers without a fraction; others as they are.
private func format(_ value: Double) -> String {
    value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value)
}

private func describe(_ window: ControlWindow) -> String {
    var states: [String] = []
    if window.focused { states.append("focused") }
    if window.minimized { states.append("minimized") }
    if window.maximized { states.append("maximized") }
    if window.fullscreen { states.append("fullscreen") }
    if window.animating { states.append("animating") }
    let output = window.output.map { "output \($0.rawValue)" } ?? "no output"
    let process = window.processId.map { "pid \($0)" } ?? "pid ?"
    let unit = window.unit ?? "unit ?"
    return
        "\(window.id)\t\(window.appId)\t\(describe(window.frame))\t\(output)\t\(process)\t\(unit)"
        + (states.isEmpty ? "" : "\t" + states.joined(separator: ","))
        + "\t\(window.title)"
}

private func describe(_ frames: ControlOutputFrames) -> String {
    let refresh =
        frames.refreshNanoseconds == 0
        ? "?" : String(format: "%.3f", 1e9 / Double(frames.refreshNanoseconds))
    var line =
        "\(frames.name)\t\(refresh)Hz\tpresented \(frames.presentedFrames)"
        + "\trepaint-wakes \(frames.repaintWakes)"
        + "\tmissed \(frames.missedDeadlines)\tunchanged \(frames.unchangedFrames)"
        + "\tcompiled \(frames.compiledPipelines)"
    if let latest = frames.latest {
        line += "\tlatest #\(latest.sequence) at \(latest.presentationNanoseconds)ns"
    }
    if frames.variableRefresh { line += "\tvariable-refresh" }
    if frames.directScanout { line += "\tdirect-scanout" }
    return line
}

private func describe(_ event: ControlEvent) -> String {
    var line = event.kind.rawValue
    if let window = event.window {
        line += "\twindow \(window.id) \(window.appId) \(describe(window.frame))"
    }
    if let output = event.output { line += "\toutput \(output.rawValue)" }
    if let presentation = event.presentation {
        line += "\t#\(presentation.sequence) at \(presentation.presentationNanoseconds)ns"
    }
    return line
}

private func defaultRender(_ response: ControlResponse) {
    switch response {
    case .accepted, .completed:
        // Silence on success is the scriptable default; the exit code carries
        // the outcome.
        break
    case .version(let value):
        let renderVersion = value.renderServer.version ?? "unavailable"
        print("control \(value.controlProtocolVersion); render \(renderVersion)")
    case .configuration(let configuration):
        print(configuration.canonicalSource)
    case .validation(let diagnostics):
        for diagnostic in diagnostics { print(diagnostic) }
    case .outputs(let snapshot):
        for output in snapshot.outputs { print(describe(output)) }
    case .binds(let snapshot):
        for bind in snapshot.binds {
            print("\(bind.keys.text)\t\(bind.action.name)")
        }
    case .windows(let windows):
        for window in windows { print(describe(window)) }
    case .frames(let frames):
        for output in frames { print(describe(output)) }
    case .event(let event):
        print(describe(event))
    case .launched(let launched):
        print("\(launched.unit)\t\(launched.processId)")
    case .watching, .capture, .recording, .recordedFrame:
        break
    case .error(let failure):
        // `perform` turns an error response into a thrown ValidationError
        // before reaching here, so this is only a backstop for other callers.
        writeStandardError(
            "error [\(failure.code.rawValue)]: \(failure.message)\n")
    }
}

/// Write to fd 2 directly. Glibc's `stderr` is a mutable global and so is not
/// concurrency-safe to reference under strict checking.
private func writeStandardError(_ text: String) {
    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBytes { buffer in
        unsafe write(2, buffer.baseAddress, buffer.count)
    }
}

private func describe(_ output: ControlOutput) -> String {
    // Millihertz keeps the interesting rates (59.94, 143.998) intact through
    // plain interpolation without locale-sensitive formatting.
    let refresh = Double(output.refreshMillihertz) / 1000
    let state = output.enabled ? "" : "\t(disabled)"
    var line =
        "\(output.name)\t\(output.width)x\(output.height)@\(refresh)Hz"
        + "\tscale \(output.scale)\tat \(output.x),\(output.y)\(state)"
    line += "\n\tmode: \(describe(output.mode))\(output.customMode ? " (custom)" : "")"
    if !output.modes.isEmpty {
        line += "\n\tmodes: " + output.modes.map(describe).joined(separator: ", ")
    }
    if let error = output.modeError { line += "\n\tmode error: \(error)" }
    if output.adaptiveSyncCapable { line += "\n\tadaptive sync: capable" }
    let vrr = output.requestedVrr.map { String($0) } ?? "auto"
    line += "\n\trequested HDR \(output.requestedHdr) VRR \(vrr)"
    if let path = output.path {
        line +=
            "\n\tgeneration \(path.generation) accepted \(path.accepted) (direct \(path.acceptedDirect), covered \(path.acceptedCovered))"
        line +=
            " presented \(path.presented) (direct \(path.presentedDirect), covered \(path.presentedCovered))"
        line += " cursor presented \(path.cursorPresented)"
        if let plane = path.displayed {
            line += "\n\tprimary \(plane.direct ? "direct" : "composed") \(plane.reason)"
            line += " overlay plane \(plane.overlayPlane)"
            line += " cursor plane \(plane.cursorPlane) plane conversion \(plane.planeConversion)"
            line += "\n\tHDR \(plane.hdr) VRR \(plane.variableRefresh)"
            if let limit = plane.linkLimit { line += " link max \(limit) bpc" }
            line +=
                "\n\t\(plane.renderNode ?? "virtual") → \(plane.displayNode ?? "virtual") \(plane.transfer)"
        }
        line += "\n\trecent " + path.recent.joined(separator: " → ")
    }
    if !output.color.isEmpty { line += "\n\tcolor: \(output.color)" }
    if let error = output.colorProfileError { line += "\n\tcolor profile error: \(error)" }
    if let error = output.hdrError { line += "\n\tHDR error: \(error)" }
    return line
}

private func describe(_ mode: ControlOutputMode) -> String {
    "\(mode.width)x\(mode.height)@\(Double(mode.refreshMillihertz) / 1000)Hz"
}

// MARK: - queries

struct Version: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Print the running compositor's version.")

    func run() throws { try perform(.version) }
}

struct Configuration: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Print the configuration currently in force.")

    func run() throws { try perform(.configuration) }
}

struct Reload: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Re-read the configuration file now.")

    func run() throws { try perform(.reloadConfiguration) }
}

struct Outputs: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the attached outputs.")

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        try perform(.outputs) { response in
            guard json, case .outputs(let snapshot) = response else {
                return defaultRender(response)
            }
            try printJSON(snapshot.outputs)
        }
    }
}

struct Binds: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the active key bindings.")

    func run() throws { try perform(.binds) }
}

struct Windows: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the windows, back to front.")

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        try perform(.windows) { response in
            guard case .windows(let windows) = response else { return defaultRender(response) }
            if json { return try printJSON(windows) }
            for window in windows { print(describe(window)) }
        }
    }
}

struct Frames: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Print each output's presentation record.")

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        try perform(.frames) { response in
            guard case .frames(let frames) = response else { return defaultRender(response) }
            if json { return try printJSON(frames) }
            for output in frames { print(describe(output)) }
        }
    }
}

struct Watch: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Print the session's events as they happen.",
        discussion: """
            Each event names the presentation that first shows it. The stream \
            ends with an error when the compositor restarts or the reader falls \
            behind.
            """)

    @Option(help: "Also report presented frames, at most this many per second and output.")
    var frames: UInt32 = 0

    @Flag(help: "Print each event as one line of JSON.")
    var json = false

    func run() throws {
        let client = try sessionClient()
        let ended: ControlFailure?
        do {
            ended = try client.watch(ControlWatch(framesPerSecond: frames)) { event in
                if json {
                    guard (try? printJSON(event)) != nil else { return false }
                } else {
                    print(describe(event))
                }
                // Flush each line, so a pipe reads events as they happen.
                fflush(nil)
                return true
            }
        } catch {
            throw ValidationError(error.message)
        }
        if let ended { throw failure(ended) }
    }
}

struct Capture: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Capture an output's frame to a PPM image.",
        discussion: """
            `composited` reads back the compositor's latest frame. `writeback` \
            captures what the display controller scans out of the next frame, \
            planes included, on outputs with a writeback connector.
            """)

    @Argument(help: "The output's ID, as `nucomp msg outputs --json` reports it.")
    var output: UInt64

    @Argument(help: "Where to write the image.")
    var file: String

    @Option(help: "composited or writeback.")
    var source: String = ControlCaptureSource.composited.rawValue

    func run() throws {
        guard let source = ControlCaptureSource(rawValue: source) else {
            throw ValidationError("unknown source '\(source)'; expected composited or writeback")
        }
        let client = try sessionClient()
        let result: Result<(ControlCapture, [UInt8]), ControlFailure>
        do {
            result = try client.capture(
                ControlCaptureRequest(output: OutputID(rawValue: output), source: source))
        } catch {
            throw ValidationError(error.message)
        }
        let (capture, pixels) = try result.mapError(failure).get()
        // Both formats store each pixel as B, G, R, then alpha or padding.
        var image = Array("P6\n\(capture.width) \(capture.height)\n255\n".utf8)
        image.reserveCapacity(image.count + Int(capture.width * capture.height) * 3)
        for row in 0..<Int(capture.height) {
            let start = row * Int(capture.stride)
            for column in 0..<Int(capture.width) {
                let pixel = start + column * 4
                image += [pixels[pixel + 2], pixels[pixel + 1], pixels[pixel]]
            }
        }
        guard FileManager.default.createFile(atPath: file, contents: Data(image)) else {
            throw ValidationError("cannot write \(file)")
        }
    }
}

// MARK: - actions

struct CloseWindow: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "close-window",
        abstract: "Close the focused window.")

    func run() throws { try perform(.action(.closeWindow)) }
}

struct MinimizeWindow: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "minimize-window",
        abstract: "Minimize the focused window.")

    func run() throws { try perform(.action(.minimizeWindow)) }
}

struct ActivateWindow: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "activate-window",
        abstract: "Bring a window to the front and focus it, restoring it if minimized.")

    @Argument(help: "The window's id, as `nucomp msg windows` lists it.")
    var id: UInt64

    func run() throws { try perform(.activateWindow(id)) }
}

struct Workspace: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Switch the focused output to a workspace.")

    @Argument(help: "1-based workspace index.")
    var index: UInt32

    func validate() throws {
        guard index >= 1 else {
            throw ValidationError("workspace index is 1-based; got 0")
        }
    }

    func run() throws { try perform(.action(.activateWorkspace(index))) }
}

struct MoveToWorkspace: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "move-to-workspace",
        abstract: "Move the focused window to a workspace.")

    @Argument(help: "1-based workspace index.")
    var index: UInt32

    func validate() throws {
        guard index >= 1 else {
            throw ValidationError("workspace index is 1-based; got 0")
        }
    }

    func run() throws { try perform(.action(.moveWindowToWorkspace(index))) }
}

struct Tile: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Tile the focused window.")

    @Argument(help: "One of: \(TileDirection.allCases.map(\.rawValue).joined(separator: ", ")).")
    var direction: String

    func run() throws {
        guard let resolved = TileDirection(rawValue: direction) else {
            throw ValidationError(
                "unknown direction '\(direction)'; expected one of "
                    + TileDirection.allCases.map(\.rawValue)
                    .joined(separator: ", "))
        }
        try perform(.action(.tile(resolved)))
    }
}

struct Launch: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Start an application in a unit of its own.",
        discussion: """
            The session runs the command as a unit of your systemd user manager, \
            which outlives the shell and ends with the session, and prints the \
            unit's name and the application's process ID.
            """)

    @Option(help: "The application's ID, which names its unit.")
    var appID: String?

    @Option(name: .customLong("env"), help: "A NAME=value to set, repeatable.")
    var environment: [String] = []

    @Option(help: "A file to append the application's output to, instead of the journal.")
    var log: String?

    @Argument(parsing: .captureForPassthrough, help: "The command and its arguments.")
    var command: [String]

    func run() throws {
        var variables: [String: String] = [:]
        for entry in environment {
            guard let separator = entry.firstIndex(of: "="), separator != entry.startIndex else {
                throw ValidationError("--env takes NAME=value, not '\(entry)'")
            }
            variables[String(entry[..<separator])] = String(entry[entry.index(after: separator)...])
        }
        let arguments = command.first == "--" ? Array(command.dropFirst()) : command
        guard !arguments.isEmpty else { throw ValidationError("name the command to launch") }
        try perform(
            .launch(
                ControlLaunch(
                    appId: appID, command: arguments, environment: variables, logFile: log)))
    }
}
