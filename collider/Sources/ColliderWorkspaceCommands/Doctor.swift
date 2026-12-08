import ArgumentParser
import ColliderCore
import ColliderRuntime
import Foundation
import NativeBuilderColliderRecipe
import SystemPackage

enum DoctorScope: String, CaseIterable, ExpressibleByArgument {
    case all
    case runtime
    case android
    case cef
}

private struct DoctorReport: Codable {
    let scope: String
    let success: Bool
    let checks: [DoctorCheck]
}

private struct DoctorCheck: Codable {
    enum Status: String, Codable {
        case planned
        case passed
        case failed
    }

    let id: String
    let scope: String
    let description: String
    let status: Status
    let detail: String?
}

struct HostPrerequisite {
    let id: String
    let scope: String
    let description: String
    let remediation: String?
    let evaluate: () async -> String?

    init(
        id: String,
        scope: String,
        description: String,
        remediation: String? = nil,
        evaluate: @escaping () async -> String?
    ) {
        self.id = id
        self.scope = scope
        self.description = description
        self.remediation = remediation
        self.evaluate = evaluate
    }
}

/// Read-only validation for the host contracts consumed by Collider workflows.
struct WorkspaceDoctor {
    let context: WorkspaceContext

    func run(
        scope: DoctorScope,
        dryRun: Bool,
        quiet: Bool = false
    ) async throws {
        let prerequisites = selectedPrerequisites(scope: scope)
        var checks: [DoctorCheck] = []
        for prerequisite in prerequisites {
            if dryRun {
                checks.append(
                    DoctorCheck(
                        id: prerequisite.id,
                        scope: prerequisite.scope,
                        description: prerequisite.description,
                        status: .planned,
                        detail: nil))
                continue
            }
            let detail = await prerequisite.evaluate()
            checks.append(
                DoctorCheck(
                    id: prerequisite.id,
                    scope: prerequisite.scope,
                    description: prerequisite.description,
                    status: detail == nil ? .failed : .passed,
                    detail: detail ?? prerequisite.remediation))
        }
        let report = DoctorReport(
            scope: scope.rawValue,
            success: checks.allSatisfy { $0.status != .failed },
            checks: checks)
        if quiet {
            // Callers that compose doctor with a machine-readable task report
            // still use the same prerequisite registry without a second payload.
        } else {
            var lines: [String] = []
            for check in checks {
                let marker =
                    switch check.status {
                    case .planned: "plan"
                    case .passed: "ok"
                    case .failed: "MISSING"
                    }
                lines.append(
                    "  \(marker.padding(toLength: 7, withPad: " ", startingAt: 0))  \(check.description)"
                        + (check.detail.map { ": \($0)" } ?? ""))
            }
            if report.success {
                lines.append(
                    dryRun
                        ? "doctor: \(scope) prerequisite plan resolved"
                        : "doctor: \(scope) host contract satisfied")
            }
            try context.console.report(report, text: lines.joined(separator: "\n"))
        }
        guard report.success else {
            let failures = checks.filter { $0.status == .failed }
            throw WorkspaceFailure.message(
                "doctor found \(failures.count) \(scope) prerequisite violation(s)")
        }
    }

    private func selectedPrerequisites(
        scope: DoctorScope
    ) -> [HostPrerequisite] {
        let role = (try? BuildExecutorContext.current())?.role
        let all =
            role == .linuxX86_64
            ? linuxRolePrerequisites + androidPrerequisites
            : runtimePrerequisites + cefPrerequisites
        let selected =
            scope == .all
            ? all
            : all.filter { $0.scope == scope.rawValue }
        var seen: Set<String> = []
        return selected.filter { seen.insert($0.id).inserted }
    }

    /// What the linux-x86_64 role builds from: Swift 6.4, the declared Ubuntu
    /// packages, and a working build sandbox.
    private var linuxRolePrerequisites: [HostPrerequisite] {
        [swiftVersion(scope: "runtime"), hostSwiftPMDriver(scope: "runtime")]
            + executables(["git", "tar", "python3", "unzip", "bwrap"], scope: "runtime")
            + [linuxPackages(scope: "runtime"), buildSandbox(scope: "runtime")]
    }

    private func linuxPackages(scope: String) -> HostPrerequisite {
        HostPrerequisite(
            id: "linux-packages",
            scope: scope,
            description: "the Ubuntu packages tools/linux-packages.txt declares",
            remediation: "run collider-setup.sh, which installs them"
        ) {
            guard
                let declared = try? String(
                    contentsOfFile: context.root.appending("tools/linux-packages.txt").string,
                    encoding: .utf8)
            else { return nil }
            let packages = declared.split(separator: "\n").map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
            guard
                let output = try? await context.run(
                    "dpkg-query",
                    ["--show", "--showformat=${Package} ${db:Status-Status}\n"] + packages,
                    capture: true)
            else { return nil }
            let installed = output.split(separator: "\n").filter { $0.hasSuffix(" installed") }
            guard installed.count == packages.count else { return nil }
            return "\(packages.count) packages installed"
        }
    }

    private func buildSandbox(scope: String) -> HostPrerequisite {
        HostPrerequisite(
            id: "build-sandbox",
            scope: scope,
            description: "bubblewrap creates the build sandbox's namespaces",
            remediation:
                "Ubuntu's AppArmor policy must let bwrap create user namespaces; "
                + "the bubblewrap package installs that profile"
        ) {
            let sandbox = BubblewrapSandbox(
                executable: "/usr/bin/bwrap",
                workspaceRoot: context.cacheRoot.appending("workspaces"))
            let probe = CommandSpec(
                executable: .named("true"),
                arguments: [],
                workingDirectory: "/",
                environment: [:])
            let requirements = ActionRequirements(
                effects: [],
                executionPlatform: .linuxX86_64Native,
                artifactTarget: .linuxX86_64)
            let wrapped = sandbox.wrapping(probe, requirements: requirements) {
                FileManager.default.fileExists(atPath: $0.string)
            }
            guard
                (try? await context.run(
                    sandbox.executable.string, wrapped.arguments, capture: true)) != nil
            else { return nil }
            return "\(sandbox.executable) with every namespace unshared"
        }
    }

    /// What the macos-arm64 role builds from. Linux and Android products
    /// arrive from the product store, so nothing Linux is required here.
    private var runtimePrerequisites: [HostPrerequisite] {
        [swiftVersion(scope: "runtime"), hostSwiftPMDriver(scope: "runtime")]
            + executables(["git", "tar", "python3", "unzip"], scope: "runtime")
            + paths(
                [
                    "Package.swift",
                    "third-party/swift-java-jni-core/Package.swift",
                ],
                under: context.root,
                scope: "runtime")
    }

    private var androidPrerequisites: [HostPrerequisite] {
        executables(
            ["swift", "swiftc", "java", "ccache"], scope: "android")
            + paths(
                [
                    "Package.swift", "core/android/gradlew",
                ],
                under: context.root,
                scope: "android")
    }

    private var cefPrerequisites: [HostPrerequisite] {
        executables(["tar", "clang"], scope: "cef")
            + paths(
                ["cef/distribution.json", "cef/entrypoint.sh"],
                under: context.root,
                scope: "cef")
    }

    /// The host answers package-graph questions with the SwiftPM fork the
    /// Linux overlay carries, so the two must be one revision. A host build of
    /// a modified or different fork would describe a graph no container build
    /// shares.
    private func hostSwiftPMDriver(scope: String) -> HostPrerequisite {
        let overlayInputs = context.root.appending(
            "collider/images/native-builder/swiftpm-overlay-inputs.json")
        return HostPrerequisite(
            id: "host-swiftpm-driver",
            scope: scope,
            description: "host SwiftPM driver built from the overlay's SwiftPM revision",
            remediation:
                "run Collider through the installed `collider` command, which rebuilds "
                + "the driver from swift-sdk/source/swift-package-manager; that "
                + "submodule and swiftPackageManagerRevision in \(overlayInputs) "
                + "must name the same commit"
        ) {
            guard
                let driver = try? HostSwiftPMDriver(
                    processEnvironment: ProcessInfo.processInfo.environment),
                let data = try? Data(contentsOf: URL(fileURLWithPath: overlayInputs.string)),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let overlay = object["swiftPackageManagerRevision"] as? String,
                driver.revision == overlay
            else { return nil }
            return "\(driver.revision) at \(driver.executable)"
        }
    }

    private func swiftVersion(scope: String) -> HostPrerequisite {
        HostPrerequisite(
            id: "swift-6.4",
            scope: scope,
            description: "Swift 6.4 toolchain"
        ) {
            guard
                let output = try? await context.run(
                    "swift", ["--version"], capture: true),
                let firstLine = output.split(separator: "\n").first,
                firstLine.contains("Swift version 6.4")
            else { return nil }
            return String(firstLine)
        }
    }

    private func executables(
        _ names: [String],
        scope: String
    ) -> [HostPrerequisite] {
        names.map { name in
            HostPrerequisite(
                id: "executable:\(name)",
                scope: scope,
                description: "executable \(name)"
            ) { executablePath(name) }
        }
    }

    private func paths(
        _ relativePaths: [String],
        under root: FilePath,
        scope: String
    ) -> [HostPrerequisite] {
        relativePaths.map { relativePath in
            let path = root.appending(relativePath).string
            return HostPrerequisite(
                id: "path:\(path)",
                scope: scope,
                description: path
            ) {
                FileManager.default.fileExists(atPath: path) ? path : nil
            }
        }
    }

    private func executablePath(_ name: String) -> String? {
        guard let path = context.environment["PATH"] else { return nil }
        for directory in path.split(separator: ":", omittingEmptySubsequences: false) {
            let candidate = URL(
                fileURLWithPath: String(directory), isDirectory: true
            )
            .appendingPathComponent(name).path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

}
