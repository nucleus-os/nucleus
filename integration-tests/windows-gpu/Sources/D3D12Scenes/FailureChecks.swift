#if os(Windows)
import GPUCore
import GPUD3D12

/// Checks of GPUD3D12 where things go wrong: each returns what failed, and
/// is empty when everything behaved.
package enum FailureChecks {
    /// Shaders that are absent, not DXIL or a damaged container fail
    /// pipeline creation with an error, and leave the device able to make
    /// and draw a valid pipeline.
    package static func invalidShaders(_ adapter: D3D12Adapter) throws -> [String] {
        var failures: [String] = []
        let vertex = SceneShaders.dxil["vertexMain"]!
        var shaders = SceneShaders.dxil
        shaders["text"] = Array("not a shader container".utf8)
        // The container's header, without the parts it promises.
        shaders["truncated"] = Array(vertex.prefix(64))
        var device = try D3D12Device(
            adapter: adapter, shaders: shaders, uniformBuffers: [0: 16], storageBuffers: [])
        let cases: [(entry: String, expected: String)] = [
            ("absent", "pipeline"), ("text", "shaderLibrary"), ("truncated", "pipeline"),
        ]
        for (entry, expected) in cases {
            do {
                _ = try device.makeRenderPipeline(
                    RenderPipelineDescriptor(
                        entry, vertexEntry: entry, fragmentEntry: "fragmentMain",
                        colorFormats: [.bgra8UnormSrgb]))
                failures.append("the \(entry) vertex shader made a pipeline")
            } catch {
                let kind =
                    switch error {
                    case .pipeline: "pipeline"
                    case .shaderLibrary: "shaderLibrary"
                    default: "\(error)"
                    }
                if kind != expected {
                    failures.append(
                        "the \(entry) vertex shader failed with \(error), expected \(expected)")
                }
            }
        }
        let target = try TriangleScene.target(&device)
        let pipeline = try TriangleScene.pipeline(&device)
        let color = try TriangleScene.color(&device)
        let arguments = TriangleScene.arguments(color)
        TriangleScene.draw(&device, into: target, pipeline: pipeline, arguments: arguments)
        device.waitIdle()
        let mismatches = TriangleScene.compare(try device.readPixels(target), drawn: true)
        if !mismatches.isEmpty {
            failures.append("after the invalid shaders, \(mismatches.count) pixels mismatched")
        }
        _ = consume color
        return failures
    }

    /// Configurations and descriptors the device cannot honour throw
    /// before or instead of reaching the GPU.
    package static func failedInitialization(_ adapter: D3D12Adapter) throws -> [String] {
        var failures: [String] = []
        let configurations: [(String, [Int: Int], Set<Int>)] = [
            ("a slot both uniform and storage", [0: 16], [0]),
            ("a slot past the last", [ArgumentTable.bufferSlots: 16], []),
            ("an empty uniform", [0: 0], []),
            ("a uniform past 64 KiB", [0: 65537], []),
        ]
        for (name, uniforms, storage) in configurations {
            do {
                _ = try D3D12Device(
                    adapter: adapter, shaders: [:], uniformBuffers: uniforms,
                    storageBuffers: storage)
                failures.append("a device opened with \(name)")
            } catch {
                if case .invalidResource = error {
                } else {
                    failures.append("\(name) failed with \(error), expected invalidResource")
                }
            }
        }
        var device = try TriangleScene.device(adapter)
        let textures: [(String, TextureDescriptor)] = [
            (
                "an unsupported format",
                TextureDescriptor(
                    "rgba8", width: 4, height: 4, format: .rgba8Unorm, usage: [.renderTarget])
            ),
            (
                "no extent",
                TextureDescriptor(
                    "empty", width: 0, height: 4, format: .bgra8UnormSrgb, usage: [.renderTarget])
            ),
            (
                "storage usage",
                TextureDescriptor(
                    "storage", width: 4, height: 4, format: .bgra8UnormSrgb,
                    usage: [.renderTarget, .storage])
            ),
            (
                "an extent past the limit",
                TextureDescriptor(
                    "wide", width: 16385, height: 4, format: .bgra8UnormSrgb, usage: [.renderTarget]
                )
            ),
        ]
        for (name, descriptor) in textures {
            do {
                _ = try device.makeTexture(descriptor)
                failures.append("a texture with \(name) was made")
            } catch {
                if case .invalidResource = error {
                } else {
                    failures.append(
                        "a texture with \(name) failed with \(error), expected invalidResource")
                }
            }
        }
        do {
            _ = try device.makeRenderPipeline(
                RenderPipelineDescriptor(
                    "rgba8", vertexEntry: "vertexMain", fragmentEntry: "fragmentMain",
                    colorFormats: [.rgba8Unorm]))
            failures.append("a pipeline for an unsupported format was made")
        } catch {
            if case .pipeline = error {
            } else {
                failures.append("a pipeline for an unsupported format failed with \(error)")
            }
        }
        let depth = try device.makeTexture(
            TextureDescriptor(
                "depth", width: 4, height: 4, format: .depth32Float, usage: [.renderTarget]))
        do {
            _ = try device.readPixels(depth)
            failures.append("a depth target's pixels were read")
        } catch {
            if case .invalidResource = error {
            } else {
                failures.append(
                    "reading a depth target failed with \(error), expected invalidResource")
            }
        }
        return failures
    }

    /// Frames that make, draw to and drop a target and a buffer each, and a
    /// pipeline every hundred, release everything once the GPU is done with
    /// it: more targets pass through than the device has render target
    /// descriptors, the device holds only what is still referenced, and the
    /// last frame draws correctly.
    package static func cleanupUnderLoad(_ adapter: D3D12Adapter) throws -> [String] {
        var failures: [String] = []
        var device = try TriangleScene.device(adapter)
        let base = device.resourceCount
        var pipeline = try TriangleScene.pipeline(&device)
        for frame in 0..<1200 {
            if frame % 100 == 99 { pipeline = try TriangleScene.pipeline(&device) }
            let target = try TriangleScene.target(&device)
            let color = try TriangleScene.color(&device)
            let arguments = TriangleScene.arguments(color)
            TriangleScene.draw(&device, into: target, pipeline: pipeline, arguments: arguments)
            // Both go while the GPU may still read them.
            _ = consume target
            _ = consume color
        }
        device.waitIdle()
        if device.resourceCount != base + 1 {
            failures.append("the device holds \(device.resourceCount - base) resources, expected 1")
        }
        let target = try TriangleScene.target(&device)
        let color = try TriangleScene.color(&device)
        let arguments = TriangleScene.arguments(color)
        TriangleScene.draw(&device, into: target, pipeline: pipeline, arguments: arguments)
        device.waitIdle()
        let mismatches = TriangleScene.compare(try device.readPixels(target), drawn: true)
        if !mismatches.isEmpty {
            failures.append("after the load, \(mismatches.count) pixels mismatched")
        }
        _ = consume color
        return failures
    }

    /// A removed device reports its removal, completes frames at once
    /// without blocking, refuses readback and releases what it held.
    package static func removal(_ adapter: D3D12Adapter) throws -> [String] {
        var failures: [String] = []
        var device = try TriangleScene.device(adapter)
        let base = device.resourceCount
        let pipeline = try TriangleScene.pipeline(&device)
        let target = try TriangleScene.target(&device)
        let color = try TriangleScene.color(&device)
        let arguments = TriangleScene.arguments(color)
        TriangleScene.draw(&device, into: target, pipeline: pipeline, arguments: arguments)
        device.waitIdle()
        if let removal = device.removal { failures.append("removed before removal: \(removal)") }
        try device.remove()
        for _ in 0..<8 {
            TriangleScene.draw(&device, into: target, pipeline: pipeline, arguments: arguments)
        }
        device.waitIdle()
        if device.removal == nil { failures.append("the removed device reports no removal") }
        do {
            _ = try device.readPixels(target)
            failures.append("the removed device read pixels")
        } catch {
            if case .deviceUnavailable = error {
            } else {
                failures.append("reading from the removed device failed with \(error)")
            }
        }
        _ = consume target
        _ = consume color
        _ = consume pipeline
        device.beginFrame()
        device.endFrame()
        device.waitIdle()
        if device.resourceCount != base {
            failures.append("the removed device holds \(device.resourceCount - base) resources")
        }
        return failures
    }
}
#endif
