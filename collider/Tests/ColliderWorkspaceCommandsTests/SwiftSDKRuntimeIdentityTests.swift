import Foundation
import SwiftTargetSDKColliderRecipe
import SystemPackage
import Testing

@testable import ColliderWorkspaceCommands

private let recipe = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("swift-sdk", isDirectory: true)

private func recipePath(_ relative: String) -> FilePath {
    FilePath(recipe.appendingPathComponent(relative).path)
}

@Test func nativeSysrootIdentityIgnoresTheSwiftToolchain() throws {
    let inputs = try SwiftTargetSDKInputs.load(from: recipePath("target-sdk-inputs.json"))
    let pkgConfig = recipePath("pkgconfig")
    func replacing(
        _ architecture: SwiftTargetSDKInputs.LinuxArchitecture,
        with change: (SwiftTargetSDKInputs.LinuxTarget) -> SwiftTargetSDKInputs.LinuxTarget
    ) throws -> SwiftTargetSDKInputs {
        var json =
            try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(inputs)) as! [String: Any]
        let targets = inputs.linuxTargets.map {
            $0.architecture == architecture ? change($0) : $0
        }
        json["linuxTargets"] = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(targets))
        return try JSONDecoder().decode(
            SwiftTargetSDKInputs.self,
            from: JSONSerialization.data(withJSONObject: json))
    }
    let otherToolchain = try replacing(.arm64) {
        .init(
            architecture: $0.architecture,
            swiftToolchain: .init(
                maximumResponseSize: $0.swiftToolchain.maximumResponseSize,
                sha256: String(repeating: "0", count: 64),
                url: $0.swiftToolchain.url),
            ubuntuPackages: $0.ubuntuPackages)
    }
    let fewerPackages = try replacing(.arm64) {
        .init(
            architecture: $0.architecture,
            swiftToolchain: $0.swiftToolchain,
            ubuntuPackages: Array($0.ubuntuPackages.dropLast()))
    }

    let first = try swiftTargetSDKNativeSysrootID(
        inputs: inputs, pkgConfigDirectory: pkgConfig)
    #expect(first.count == 24)
    #expect(
        try swiftTargetSDKNativeSysrootID(
            inputs: otherToolchain, pkgConfigDirectory: pkgConfig) == first)
    #expect(
        try swiftTargetSDKNativeSysrootID(
            inputs: fewerPackages, pkgConfigDirectory: pkgConfig) != first)
}
