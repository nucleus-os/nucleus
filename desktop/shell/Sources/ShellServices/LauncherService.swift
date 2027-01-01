internal import Foundation
import DesktopControlClient
import ControlProtocol
import BitmeadowDiagnostics

@MainActor
package final class LauncherService {
    package let catalog: ApplicationCatalog
    private let desktopProvider: DesktopApplicationProvider?

    package init(
        catalog: ApplicationCatalog = ApplicationCatalog(),
        desktopProvider: DesktopApplicationProvider? = DesktopApplicationProvider()
    ) {
        self.catalog = catalog
        self.desktopProvider = desktopProvider
        if let desktopProvider {
            catalog.attach(desktopProvider)
        }
    }

    package func reloadDesktopApplications() {
        desktopProvider?.reload()
    }

    package func applications() -> [ApplicationRecord] {
        catalog.applications
    }

    package func launch(
        applicationID: ApplicationID,
        activationToken: String? = nil
    ) -> ApplicationLaunchResult {
        catalog.launch(
            ApplicationLaunchRequest(
                applicationID: applicationID,
                activationToken: activationToken))
    }

    @discardableResult
    package func launchPreferred(ids: [String], fallback: [String]) -> Bool {
        for rawID in ids {
            guard let applicationID = ApplicationID(rawValue: rawID) else { continue }
            let result = launch(applicationID: applicationID)
            if result.succeeded {
                return true
            }
        }
        guard let desktopProvider else { return false }
        return desktopProvider.launchCommand(fallback).succeeded
    }
}

/// Launches applications through the session, which starts each in a unit
/// of the user's systemd manager, so an application outlives the shell.
@MainActor
final class DesktopProcessLauncher {
    func launch(
        _ arguments: [String],
        application: ApplicationRecord?
    ) -> ApplicationLaunchResult {
        let launchArguments: [String]
        if let application, isFirefox(application, arguments: arguments) {
            launchArguments = Self.adjustedFirefoxArguments(arguments)
        } else {
            launchArguments = arguments
        }
        let appID = application.map {
            $0.providerLaunchID.hasSuffix(".desktop")
                ? String($0.providerLaunchID.dropLast(".desktop".count)) : $0.providerLaunchID
        }
        return spawn(launchArguments, appID: appID)
    }

    private func spawn(_ args: [String], appID: String?) -> ApplicationLaunchResult {
        guard !args.isEmpty else {
            return .failed(.launchFailed("the launch command is empty"))
        }
        let request = ControlLaunch(appId: appID, command: Self.adjustedArguments(args))
        let client: ControlClient
        do {
            client = try ControlClient()
        } catch {
            return .failed(.launchFailed(error.message))
        }
        // The session answers once the application's executable runs; the
        // shell keeps drawing meanwhile.
        Task.detached {
            let failure: String?
            do {
                switch try client.send(.launch(request)) {
                case .launched: failure = nil
                case .error(let error): failure = error.message
                default: failure = "the session answered the launch with something else"
                }
            } catch {
                failure = (error as? ControlClientError)?.message ?? "\(error)"
            }
            if let failure {
                BitmeadowLogger(subsystem: "shell").warning(
                    "launching \(request.command.joined(separator: " ")) failed: \(failure)")
            }
        }
        return .created
    }

    private func isFirefox(_ app: ApplicationRecord, arguments: [String]) -> Bool {
        let ids = [app.id.rawValue, app.providerLaunchID]
        return ids.contains { value in
            let lower = value.lowercased()
            return lower == "firefox" || lower == "firefox.desktop"
                || lower.hasSuffix("-firefox.desktop")
                || lower.contains("org.mozilla.firefox")
        } || arguments.first.map(Self.isFirefoxExecutable) == true
    }

    static func adjustedArguments(_ args: [String]) -> [String] {
        let sanitized = sanitizedSessionEnvironmentOverrides(expandedEnvSplitArguments(args))
        guard let executableIndex = executableArgumentIndex(in: sanitized) else {
            return sanitized
        }
        let executable = sanitized[executableIndex]
        if isFirefoxExecutable(executable) {
            return adjustedFirefoxArguments(sanitized)
        }
        if isChromeExecutable(executable) {
            return adjustedChromeArguments(sanitized)
        }
        return sanitized
    }

    private static func adjustedFirefoxArguments(_ args: [String]) -> [String] {
        var adjusted = args
        if !containsFirefoxProfileOverride(adjusted) {
            adjusted += ["-P", "BitmeadowProfile"]
        }
        if !containsFirefoxNoRemote(adjusted) {
            adjusted.append("-no-remote")
        }
        return adjusted
    }

    private static func containsFirefoxProfileOverride(_ args: [String]) -> Bool {
        args.contains { arg in
            arg.hasPrefix("-P") || arg == "--profile" || arg.hasPrefix("--profile=")
                || arg == "-profile"
                || arg.hasPrefix("-profile=")
        }
    }

    private static func containsFirefoxNoRemote(_ args: [String]) -> Bool {
        args.contains { arg in
            arg == "-no-remote" || arg == "--no-remote"
        }
    }

    /// Force Chrome/Chromium onto native Wayland with server-side window
    /// decorations so it honors the compositor's xdg-decoration `server_side`
    /// mode and stops drawing its own client-side titlebar and rounded corners
    /// (which otherwise double up under the compositor's chrome).
    private static func adjustedChromeArguments(_ args: [String]) -> [String] {
        var adjusted = args
        if !containsChromeOzonePlatform(adjusted) {
            adjusted.append("--ozone-platform=wayland")
        }
        if !containsChromeWaylandDecorations(adjusted) {
            adjusted.append("--enable-features=WaylandWindowDecorations")
        }
        return adjusted
    }

    private static func containsChromeOzonePlatform(_ args: [String]) -> Bool {
        args.contains { $0 == "--ozone-platform" || $0.hasPrefix("--ozone-platform=") }
    }

    private static func containsChromeWaylandDecorations(_ args: [String]) -> Bool {
        args.contains { arg in
            arg.hasPrefix("--enable-features=") && arg.contains("WaylandWindowDecorations")
        }
    }

    private static func executableArgumentIndex(in args: [String]) -> Int? {
        guard let first = args.first else { return nil }
        if isEnvExecutable(first) {
            return envPayloadIndex(in: args)
        }
        return 0
    }

    private static func expandedEnvSplitArguments(_ args: [String]) -> [String] {
        guard let first = args.first, isEnvExecutable(first) else {
            return args
        }

        var expanded = [first]
        var index = 1
        while index < args.count {
            let arg = args[index]
            if arg == "-S" || arg == "--split-string" {
                if index + 1 < args.count {
                    expanded.append(contentsOf: splitEnvString(args[index + 1]))
                    index += 2
                } else {
                    index += 1
                }
                continue
            }
            if arg.hasPrefix("--split-string=") {
                expanded.append(
                    contentsOf: splitEnvString(String(arg.dropFirst("--split-string=".count))))
                index += 1
                continue
            }
            if arg.hasPrefix("-S"), arg.count > 2 {
                expanded.append(contentsOf: splitEnvString(String(arg.dropFirst(2))))
                index += 1
                continue
            }
            expanded.append(arg)
            index += 1
        }
        return expanded
    }

    private static func splitEnvString(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false

        for character in text {
            if escaping {
                current.append(character)
                escaping = false
                continue
            }
            if character == "\\" {
                escaping = true
                continue
            }
            if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else {
                    current.append(character)
                }
                continue
            }
            if character == "'" || character == "\"" {
                quote = character
                continue
            }
            if character.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
                continue
            }
            current.append(character)
        }
        if escaping {
            current.append("\\")
        }
        if quote != nil {
            return []
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func envPayloadIndex(in args: [String]) -> Int? {
        var index = 1
        while index < args.count {
            let arg = args[index]
            if arg == "-i" || arg == "-" || arg == "--ignore-environment" {
                index += 1
                continue
            }
            if arg == "-u" || arg == "--unset" || arg == "-C" || arg == "--chdir" || arg == "-a"
                || arg == "--argv0" || arg == "-S" || arg == "--split-string"
            {
                index += 2
                continue
            }
            if arg.hasPrefix("-u") || arg.hasPrefix("--unset=") || arg.hasPrefix("-C")
                || arg.hasPrefix("--chdir=") || arg.hasPrefix("-a") || arg.hasPrefix("--argv0=")
                || arg.hasPrefix("-S") || arg.hasPrefix("--split-string=")
            {
                index += 1
                continue
            }
            if arg.hasPrefix("-") {
                index += 1
                continue
            }
            if environmentAssignmentKey(arg) != nil {
                index += 1
                continue
            }
            return index
        }
        return nil
    }

    private static func environmentAssignmentKey(_ arg: String) -> String? {
        guard let equals = arg.firstIndex(of: "="), equals != arg.startIndex else {
            return nil
        }
        let key = String(arg[..<equals])
        return key.contains("/") ? nil : key
    }

    private static func sanitizedSessionEnvironmentOverrides(_ args: [String]) -> [String] {
        guard let first = args.first, isEnvExecutable(first) else {
            return args
        }

        var sanitized = [first]
        var index = 1
        while index < args.count {
            let arg = args[index]

            if arg == "-i" || arg == "-" || arg == "--ignore-environment" {
                index += 1
                continue
            }

            if arg == "--" {
                sanitized.append(arg)
                index += 1
                continue
            }

            if arg == "-u" || arg == "--unset" {
                guard index + 1 < args.count else {
                    sanitized.append(arg)
                    index += 1
                    continue
                }
                let key = args[index + 1]
                if isSessionEnvironmentKey(key) {
                    index += 2
                    continue
                }
                sanitized.append(arg)
                sanitized.append(key)
                index += 2
                continue
            }
            if arg.hasPrefix("--unset=") {
                let key = String(arg.dropFirst("--unset=".count))
                if !isSessionEnvironmentKey(key) {
                    sanitized.append(arg)
                }
                index += 1
                continue
            }
            if arg.hasPrefix("-u"), arg.count > 2 {
                let key = String(arg.dropFirst(2))
                if !isSessionEnvironmentKey(key) {
                    sanitized.append(arg)
                }
                index += 1
                continue
            }

            if arg == "-C" || arg == "--chdir" || arg == "-a" || arg == "--argv0" || arg == "-S"
                || arg == "--split-string"
            {
                sanitized.append(arg)
                if index + 1 < args.count {
                    sanitized.append(args[index + 1])
                    index += 2
                } else {
                    index += 1
                }
                continue
            }
            if arg.hasPrefix("--chdir=") || arg.hasPrefix("--argv0=")
                || arg.hasPrefix("--split-string=")
                || arg.hasPrefix("-C") || arg.hasPrefix("-a") || arg.hasPrefix("-S")
            {
                sanitized.append(arg)
                index += 1
                continue
            }

            if arg.hasPrefix("-") {
                sanitized.append(arg)
                index += 1
                continue
            }

            if let key = environmentAssignmentKey(arg) {
                if !isSessionEnvironmentKey(key) {
                    sanitized.append(arg)
                }
                index += 1
                continue
            }

            sanitized.append(contentsOf: args[index...])
            break
        }
        return sanitized
    }

    private static func isSessionEnvironmentKey(_ key: String) -> Bool {
        sessionEnvironmentKeys.contains(key)
    }

    private static func isFirefoxExecutable(_ executable: String) -> Bool {
        let lower = URL(fileURLWithPath: executable).lastPathComponent.lowercased()
        return lower == "firefox" || lower == "firefox-bin" || lower == "org.mozilla.firefox"
    }

    private static func isChromeExecutable(_ executable: String) -> Bool {
        let lower = URL(fileURLWithPath: executable).lastPathComponent.lowercased()
        return lower.contains("chrome") || lower.contains("chromium")
    }

    private static func isEnvExecutable(_ executable: String) -> Bool {
        URL(fileURLWithPath: executable).lastPathComponent == "env"
    }

    private static let sessionEnvironmentKeys = [
        "BITMEADOW_SESSION_ID",
        "BITMEADOW_SESSION_RUNTIME_DIR",
        "BITMEADOW_SESSION_STATE_ROOT",
        "BITMEADOW_EPHEMERAL_CONFIG",
        "XDG_RUNTIME_DIR",
        "DBUS_SESSION_BUS_ADDRESS",
        "DBUS_STARTER_ADDRESS",
        "DBUS_STARTER_BUS_TYPE",
        "XDG_CONFIG_HOME",
        "XDG_DATA_HOME",
        "XDG_STATE_HOME",
        "XDG_CACHE_HOME",
        "GIT_CONFIG_GLOBAL",
        "PIPEWIRE_RUNTIME_DIR",
        "PIPEWIRE_REMOTE",
        "PULSE_SERVER",
        "WAYLAND_DISPLAY",
        "WAYLAND_SOCKET",
        "DISPLAY",
        "XAUTHORITY",
        "XDG_SESSION_TYPE",
        "XDG_CURRENT_DESKTOP",
        "XDG_SESSION_DESKTOP",
        "DESKTOP_SESSION",
    ]

}
