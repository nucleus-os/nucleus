import D3D12Scenes
import GPUD3D12
import ucrt

/// Runs one GPUD3D12 check on the GPU it runs on, named by its argument,
/// and exits 0 once it passed. With no argument it draws the triangle scene
/// with its front face in front and then behind.
@main
enum D3D12Fixture {
    static func main() {
        let checks: [String: (D3D12Adapter) throws -> [String]] = [
            "--invalid-shaders": FailureChecks.invalidShaders,
            "--failed-initialization": FailureChecks.failedInitialization,
            "--cleanup-under-load": FailureChecks.cleanupUnderLoad,
            "--removal": FailureChecks.removal,
            "--present": { try PresentationChecks.present($0, validation: false) },
            "--resize": { try PresentationChecks.resize($0, validation: false) },
            "--hidden": { try PresentationChecks.hidden($0, validation: false) },
            "--pacing": { try PresentationChecks.pacing($0, validation: false) },
            "--teardown": { try PresentationChecks.teardown($0, validation: false) },
        ]
        do {
            let failures: [String]
            if let name = CommandLine.arguments.dropFirst().first {
                guard let check = checks[name] else {
                    print("unknown check \(name)")
                    exit(2)
                }
                failures = try check(.highPerformance)
            } else {
                let outcome = try TriangleScene.run(adapter: .highPerformance)
                print("adapter: \(outcome.adapterName)")
                failures =
                    outcome.front.prefix(8).map { "front: \($0)" }
                    + outcome.back.prefix(8).map { "back: \($0)" }
            }
            for failure in failures { print(failure) }
            print(failures.isEmpty ? "passed" : "\(failures.count) failures")
            exit(failures.isEmpty ? 0 : 1)
        } catch {
            print("failed: \(error)")
            exit(1)
        }
    }
}
