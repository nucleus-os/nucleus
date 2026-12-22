public import Foundation
internal import GPUCore

/// The compiled shaders a `GPUView`'s device loads, and the buffer slots they
/// declare.
public struct GPUViewShaders: Sendable {
    enum Source {
        case directory(URL)
        case modules([String: [UInt32]])
    }

    let source: Source
    let uniformBuffers: [Int: Int]
    let storageBuffers: Set<Int>

    /// Shaders built into a resource directory, usually `Bundle.module`'s.
    /// Linux reads each `.spv` file there as the module its name gives. The
    /// view reads them while it prepares and reports a failure as its state.
    ///
    /// `uniformBuffers` holds each uniform slot's byte count.
    public init(
        directory: URL, uniformBuffers: [Int: Int] = [:], storageBuffers: Set<Int> = []
    ) {
        source = .directory(directory)
        self.uniformBuffers = uniformBuffers
        self.storageBuffers = storageBuffers
    }

    /// SPIR-V modules already in memory, by entry name.
    public init(
        modules: [String: [UInt32]], uniformBuffers: [Int: Int] = [:],
        storageBuffers: Set<Int> = []
    ) {
        source = .modules(modules)
        self.uniformBuffers = uniformBuffers
        self.storageBuffers = storageBuffers
    }

    /// Read the modules. This blocks on the file system.
    func load() throws -> [String: [UInt32]] {
        switch source {
        case .modules(let modules): return modules
        case .directory(let directory):
            var modules: [String: [UInt32]] = [:]
            let files = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "spv" {
                let data = try Data(contentsOf: file)
                guard data.count >= 20, data.count % 4 == 0,
                    data.starts(with: [0x03, 0x02, 0x23, 0x07])
                else {
                    throw GPUError.shaderLibrary("\(file.lastPathComponent) is not SPIR-V")
                }
                var words = [UInt32](repeating: 0, count: data.count / 4)
                _ = words.withUnsafeMutableBytes { unsafe data.copyBytes(to: $0) }
                modules[file.deletingPathExtension().lastPathComponent] = words
            }
            guard !modules.isEmpty else {
                throw GPUError.shaderLibrary("No SPIR-V modules in \(directory.path)")
            }
            return modules
        }
    }
}
