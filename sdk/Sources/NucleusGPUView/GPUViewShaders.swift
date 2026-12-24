#if arch(wasm32)
internal import Nucleus
#elseif os(Android)
public import FoundationEssentials
#else
public import Foundation
#endif
internal import NucleusGPU

/// The compiled shaders a `GPUView`'s device loads, and the buffer slots they
/// declare.
public struct GPUViewShaders: Sendable {
    enum Source {
        #if arch(wasm32)
        case modules([String: String])
        case missing(String)
        #else
        case directory(URL)
        #endif
        #if os(macOS)
        case metal(MetalDevice.ShaderSource)
        #elseif os(Windows)
        case containers([String: [UInt8]])
        #elseif !arch(wasm32)
        case modules([String: [UInt32]])
        #endif
    }

    let source: Source
    let uniformBuffers: [Int: Int]
    let storageBuffers: Set<Int>

    #if !arch(wasm32)
    /// Shaders at a local directory's file URL, usually in `Bundle.module`.
    /// Linux and Android read each `.spv` file there as the module its name
    /// gives, Windows each `.dxil` file, and macOS `default.metallib`. The view
    /// reads them while it prepares and reports a failure as its state.
    ///
    /// `uniformBuffers` holds each uniform slot's byte count. Metal needs
    /// neither set of slots and ignores them.
    public init(
        directory: URL, uniformBuffers: [Int: Int] = [:], storageBuffers: Set<Int> = []
    ) {
        self.init(
            .directory(directory), uniformBuffers: uniformBuffers, storageBuffers: storageBuffers)
    }
    #endif

    private init(_ source: Source, uniformBuffers: [Int: Int], storageBuffers: Set<Int>) {
        self.source = source
        self.uniformBuffers = uniformBuffers
        self.storageBuffers = storageBuffers
    }

    #if os(macOS)
    /// A Metal library on disk, or Metal source to compile while the view
    /// prepares.
    public init(_ source: MetalDevice.ShaderSource) {
        self.init(.metal(source), uniformBuffers: [:], storageBuffers: [])
    }

    func load() throws -> MetalDevice.ShaderSource {
        switch source {
        case .metal(let source): return source
        case .directory(let directory):
            let library = directory.appending(path: "default.metallib")
            guard FileManager.default.fileExists(atPath: library.path) else {
                throw GPUError.shaderLibrary("No default.metallib in \(directory.path)")
            }
            return .library(library)
        }
    }
    #elseif os(Windows)
    /// Signed DXIL containers already in memory, by entry name.
    public init(
        containers: [String: [UInt8]], uniformBuffers: [Int: Int] = [:],
        storageBuffers: Set<Int> = []
    ) {
        self.init(
            .containers(containers), uniformBuffers: uniformBuffers, storageBuffers: storageBuffers)
    }

    /// Read the containers. This blocks on the file system.
    func load() throws -> [String: [UInt8]] {
        switch source {
        case .containers(let containers): return containers
        case .directory(let directory):
            var containers: [String: [UInt8]] = [:]
            let files = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "dxil" {
                let data = try Data(contentsOf: file)
                guard data.starts(with: Array("DXBC".utf8)) else {
                    throw GPUError.shaderLibrary("\(file.lastPathComponent) is not DXIL")
                }
                containers[file.deletingPathExtension().lastPathComponent] = Array(data)
            }
            guard !containers.isEmpty else {
                throw GPUError.shaderLibrary("No DXIL containers in \(directory.path)")
            }
            return containers
        }
    }
    #elseif arch(wasm32)
    /// WGSL already in memory, by entry name.
    public init(
        modules: [String: String], uniformBuffers: [Int: Int] = [:],
        storageBuffers: Set<Int> = []
    ) {
        self.init(
            .modules(modules), uniformBuffers: uniformBuffers, storageBuffers: storageBuffers)
    }

    /// The application's own `.wgsl` resources, which the browser build makes
    /// from the Slang files the `NucleusShaders` plugin compiles natively. The
    /// view reports a missing one as its state.
    @MainActor
    public init(
        entries: [String], uniformBuffers: [Int: Int] = [:], storageBuffers: Set<Int> = []
    ) {
        var modules: [String: String] = [:]
        for entry in entries { modules[entry] = WebResources.text(named: entry + ".wgsl") }
        let missing = entries.first { modules[$0] == nil }
        self.init(
            missing.map { .missing($0) } ?? .modules(modules), uniformBuffers: uniformBuffers,
            storageBuffers: storageBuffers)
    }

    func load() throws -> [String: String] {
        switch source {
        case .modules(let modules): return modules
        case .missing(let entry): throw GPUError.shaderLibrary("No \(entry).wgsl resource")
        }
    }
    #else
    /// SPIR-V modules already in memory, by entry name.
    public init(
        modules: [String: [UInt32]], uniformBuffers: [Int: Int] = [:],
        storageBuffers: Set<Int> = []
    ) {
        self.init(
            .modules(modules), uniformBuffers: uniformBuffers, storageBuffers: storageBuffers)
    }

    /// Read the modules. This blocks on the file system.
    func load() throws -> [String: [UInt32]] {
        switch source {
        case .modules(let modules): return modules
        case .directory(let directory):
            var modules: [String: [UInt32]] = [:]
            guard directory.isFileURL else {
                throw GPUError.shaderLibrary("Expected a local shader directory")
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            for name in names {
                let file = directory.appendingPathComponent(name)
                guard file.pathExtension == "spv" else { continue }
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
    #endif
}
