import CEFColliderRecipe
import ColliderCore
import Foundation
import NativeBuilderColliderRecipe
import SystemPackage
import Testing

private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

private func pinnedDistribution() throws -> CEFDistribution {
    try JSONDecoder().decode(
        CEFDistribution.self,
        from: Data(contentsOf: repositoryRoot.appendingPathComponent("cef/distribution.json")))
}

private func decoded(_ json: String) throws -> CEFDistribution {
    try JSONDecoder().decode(CEFDistribution.self, from: Data(json.utf8))
}

private func manifestJSON(
    cefCommit: String = "89004482e7003e635a6178275ac8c294c1512103",
    libraries: [String] = ["libc.so.6", "libnss3.so"],
    targetNames: [String] = ["linux-arm64", "linux-x86_64", "macos-arm64"]
) -> String {
    let platforms = [
        "linux-arm64": "linuxarm64", "linux-x86_64": "linux64", "macos-arm64": "macosarm64",
    ]
    let targets = targetNames.map { name in
        """
        {"name": "\(name)", "platform": "\(platforms[name] ?? "unknown")",
         "sha1": "\(String(repeating: "a", count: 40))",
         "sha256": "\(String(repeating: "b", count: 64))", "size": 1}
        """
    }
    return """
        {
          "cefVersion": "158.0.7+g8900448+chromium-158.0.8127.108",
          "cefCommit": "\(cefCommit)",
          "chromiumVersion": "158.0.8127.108",
          "chromiumCommit": "5ff9b21a37fbc784561076fb23670ae4694bb605",
          "linuxHostLibraries": [\(libraries.map { "\"\($0)\"" }.joined(separator: ", "))],
          "targets": [\(targets.joined(separator: ", "))]
        }
        """
}

@Test func thePinnedDistributionIsValidAndNamesItsArchives() throws {
    let distribution = try pinnedDistribution()
    try distribution.validate()
    #expect(distribution.majorVersion == 158)
    #expect(
        distribution.url(.linuxX86_64).absoluteString
            == "https://cef-builds.spotifycdn.com/cef_binary_158.0.7%2Bg8900448%2Bchromium-158.0.8127.108_linux64_minimal.tar.bz2"
    )
    #expect(
        distribution.directoryName(.macOSARM64)
            == "cef_binary_158.0.7+g8900448+chromium-158.0.8127.108_macosarm64_minimal")
}

@Test func validationRejectsAManifestThatDisagreesWithItself() throws {
    try decoded(manifestJSON()).validate()
    #expect(throws: CEFDistributionFailure.self) {
        try decoded(manifestJSON(cefCommit: "1234567" + String(repeating: "0", count: 33)))
            .validate()
    }
    #expect(throws: CEFDistributionFailure.self) {
        try decoded(manifestJSON(libraries: ["libnss3.so", "libc.so.6"])).validate()
    }
    #expect(throws: CEFDistributionFailure.self) {
        try decoded(manifestJSON(targetNames: ["linux-arm64", "macos-arm64"])).validate()
    }
}

@Test func everyTargetPackagesFromItsOwnDigestPinnedDownload() throws {
    let root = FilePath("/state")
    var producer = TaskBuilder(
        id: TaskID(rawValue: "native.builder-dependencies"),
        component: ComponentID(rawValue: "native"))
    let image: ArtifactReference = try producer.output(
        "image-id", path: root.appending("native/image-id"), validation: .regularFile)
    var overlayProducer = TaskBuilder(
        id: TaskID(rawValue: "native.swiftpm-overlay-artifact"),
        component: ComponentID(rawValue: "native"))
    let overlay: ArtifactReference = try overlayProducer.output(
        "root", path: root.appending("native/overlay"), validation: .nonEmptyDirectory)
    let layout = CEFLayout(
        cacheRoot: root.appending("cache/cef"), artifactRoot: root.appending("artifacts/cef"))
    let tasks = try CEFColliderRecipe.tasks(
        distribution: try pinnedDistribution(),
        manifest: FilePath(repositoryRoot.appendingPathComponent("cef/distribution.json").path),
        entrypoint: FilePath(repositoryRoot.appendingPathComponent("cef/entrypoint.sh").path),
        layout: layout,
        builder: NativeOCIBaseConfiguration(
            image: image, swiftPMOverlay: overlay, ccache: root.appending("ccache"),
            environment: [:], swiftPMOverlayRevision: String(repeating: "c", count: 40),
            androidNDKRoot: "/opt/android-ndk-r30"))
    func task(_ id: TaskID) throws -> TaskDeclaration {
        try #require(tasks.first { $0.id == id })
    }
    for target in CEFTarget.allCases {
        let distribution = try task(CEFTaskIDs.distribution(target))
        #expect(
            distribution.outputs.map(\.path) == [layout.artifactRoot.appending(target.rawValue)])
        if target.linuxArchitecture == nil {
            #expect(distribution.dependencies == [CEFTaskIDs.download(target)])
        } else {
            #expect(Set(distribution.dependencies).isSuperset(of: [CEFTaskIDs.unpack(target)]))
            #expect(
                Set(distribution.dependencies).contains(
                    TaskID(rawValue: "native.builder-dependencies")))
            #expect(
                try task(CEFTaskIDs.unpack(target)).dependencies == [CEFTaskIDs.download(target)])
        }
    }
    #expect(tasks.count == 3 + 2 + 3)
}
