import Foundation
import PackagePlugin

/// Compile one annotated entry point per .slang file. Shared includes live
/// beside those files under Shaders and invalidate the consuming target.
@main
struct BitmeadowShaders: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        guard let module = target as? SourceModuleTarget else { return [] }
        let root = module.directoryURL.appending(path: "Shaders")
        let inputs = try FileManager.default.subpathsOfDirectory(atPath: root.path)
            .sorted().map { root.appending(path: $0) }
        let compiler = try context.tool(named: "slangc")
        // The headers the SDK ships, beside its manifest.
        let shipped = context.package.dependencies
            .map { $0.package.directoryURL.appending(path: "Shaders") }
            .first {
                FileManager.default.fileExists(
                    atPath: $0.appending(path: "BitmeadowGPUView.slangh").path)
            }
        let include = shipped.map { ["-I", $0.path] } ?? []
        let headers =
            inputs.filter { $0.pathExtension == "slangh" }
            + (shipped.map { [$0.appending(path: "BitmeadowGPUView.slangh")] } ?? [])
        return inputs.filter { $0.pathExtension == "slang" }.map { file in
            let entry = file.deletingPathExtension().lastPathComponent
            let output = context.pluginWorkDirectoryURL.appending(path: entry + ".spv")
            return .buildCommand(
                displayName: "Compile \(file.lastPathComponent) for Vulkan",
                executable: compiler.url,
                arguments: [
                    file.path, "-entry", entry, "-target", "spirv", "-profile", "spirv_1_5",
                    "-matrix-layout-column-major",
                ] + include + ["-o", output.path],
                inputFiles: [file] + headers, outputFiles: [output])
        }
    }
}
