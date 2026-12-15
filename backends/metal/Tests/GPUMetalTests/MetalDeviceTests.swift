// The Metal 4 backend against a real GPU. Run with MTL_DEBUG_LAYER=1 and
// MTL_SHADER_VALIDATION=1 (scripts/gpu-tests.sh) so API misuse and out-of-bounds shader access
// fail the run.

#if canImport(Metal)
import GPUCore
import GPUMetal
import Testing

struct Params: BitwiseCopyable {
    var count: UInt32
    var mul: UInt32
    var add: UInt32
    var pad: UInt32 = 0
}

func makeDevice() throws -> MetalDevice {
    try MetalDevice(shaders: .source(testShaders))
}

/// Reads `count` values back from a buffer after the GPU is idle.
func readBack<T: BitwiseCopyable>(
    _ device: inout MetalDevice, _ buffer: borrowing GPUBuffer, count: Int, as: T.Type, zero: T
) -> [T] {
    device.waitIdle()
    var out = [T](repeating: zero, count: count)
    var span = out.mutableSpan
    device.read(buffer, offset: 0, into: &span)
    return out
}

@Suite(.serialized) struct MetalDeviceTests {
    @Test func rejectedRequestsLeaveTheDeviceUsable() throws {
        var device = try makeDevice()
        do {
            _ = try device.makeBuffer(BufferDescriptor("oversized", size: .max))
            Issue.record("accepted an oversized buffer")
        } catch GPUError.allocationFailed {}
        do {
            _ = try device.makeTexture(
                TextureDescriptor(
                    "multisample upload", width: 4, height: 4, format: .rgba8Unorm,
                    usage: .renderTarget, cpuAccess: true, sampleCount: 4))
            Issue.record("accepted a CPU-accessible multisample texture")
        } catch GPUError.invalidResource {}
        #expect(device.liveBufferCount == 0)
        #expect(device.liveTextureCount == 0)
        let buffer = try device.makeBuffer(BufferDescriptor("valid", size: 16))
        #expect(buffer.info.size == 16)
    }

    @Test func textureViewRejectsAnotherDevicesSlot() throws {
        var owner = try makeDevice()
        var other = try makeDevice()
        let descriptor = TextureDescriptor(
            "shared index", width: 2, height: 2, format: .rgba8Unorm, usage: .sampled)
        let texture = try owner.makeTexture(descriptor)
        let local = try other.makeTexture(descriptor)
        #expect(texture.handle.index == local.handle.index)
        do {
            _ = try other.makeView(of: texture, slice: 0, mip: 0)
            Issue.record("accepted a foreign texture")
        } catch GPUError.invalidResource {}
        _ = try other.makeView(of: local, slice: 0, mip: 0)
    }

    @Test func uploadAndReadBack() throws {
        var device = try makeDevice()
        let buffer = try device.makeBuffer(BufferDescriptor("round_trip", size: 64 * 4))
        let values = (0..<64).map { UInt32($0 * 3 + 1) }
        device.write(values.span, to: buffer, offset: 0)
        // A sub-range at an offset.
        let patch: [UInt32] = [99, 98]
        device.write(patch.span, to: buffer, offset: 8)
        var expected = values
        expected[2] = 99
        expected[3] = 98
        #expect(readBack(&device, buffer, count: 64, as: UInt32.self, zero: 0) == expected)
    }

    @Test func computeDispatchWithInlineConstants() throws {
        var device = try makeDevice()
        let pipeline = try device.makeComputePipeline("scale_add")
        let count = 1000
        let buffer = try device.makeBuffer(BufferDescriptor("data", size: count * 4))
        let initial = (0..<count).map { UInt32($0) }
        device.write(initial.span, to: buffer, offset: 0)
        device.frame { frame in
            frame.compute("scale_add") { pass in
                pass.setConstants(Params(count: UInt32(count), mul: 3, add: 7), at: 1)
                pass.dispatch(
                    pipeline.handle, ArgumentTable().buffer(buffer.handle, at: 0),
                    threads: SIMD3(UInt32(count), 1, 1), groupSize: SIMD3(64, 1, 1))
            }
        }
        let out = readBack(&device, buffer, count: count, as: UInt32.self, zero: 0)
        #expect(out == (0..<count).map { UInt32($0 * 3 + 7) })
    }

    @Test func spanConstants() throws {
        var device = try makeDevice()
        let pipeline = try device.makeComputePipeline("sum_constants")
        let buffer = try device.makeBuffer(BufferDescriptor("sum", size: 16))
        let values: [UInt32] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
        device.frame { frame in
            frame.compute("sum") { pass in
                pass.setConstants(values.span, at: 1)
                pass.setConstants(UInt32(values.count), at: 2)
                pass.dispatch(
                    pipeline.handle, ArgumentTable().buffer(buffer.handle, at: 0),
                    threads: SIMD3(1, 1, 1), groupSize: SIMD3(1, 1, 1))
            }
        }
        #expect(readBack(&device, buffer, count: 1, as: UInt32.self, zero: 0) == [55])
    }

    /// Metal snapshots the argument table at each dispatch: rebinding between dispatches of one
    /// pass must not change what earlier dispatches see.
    @Test func argumentTablesAreSnapshotPerDispatch() throws {
        var device = try makeDevice()
        let pipeline = try device.makeComputePipeline("scale_add")
        let count = 256
        let a = try device.makeBuffer(BufferDescriptor("a", size: count * 4))
        let b = try device.makeBuffer(BufferDescriptor("b", size: count * 4))
        let ones = [UInt32](repeating: 1, count: count)
        device.write(ones.span, to: a, offset: 0)
        device.write(ones.span, to: b, offset: 0)
        device.frame { frame in
            frame.compute("snapshots") { pass in
                pass.setConstants(Params(count: UInt32(count), mul: 10, add: 0), at: 1)
                pass.dispatch(
                    pipeline.handle, ArgumentTable().buffer(a.handle, at: 0),
                    threads: SIMD3(UInt32(count), 1, 1), groupSize: SIMD3(64, 1, 1))
                pass.setConstants(Params(count: UInt32(count), mul: 1, add: 5), at: 1)
                pass.dispatch(
                    pipeline.handle, ArgumentTable().buffer(b.handle, at: 0),
                    threads: SIMD3(UInt32(count), 1, 1), groupSize: SIMD3(64, 1, 1))
            }
        }
        #expect(
            readBack(&device, a, count: count, as: UInt32.self, zero: 0)
                == [UInt32](repeating: 10, count: count))
        #expect(
            readBack(&device, b, count: count, as: UInt32.self, zero: 0)
                == [UInt32](repeating: 6, count: count))
    }

    /// A barrier inside a pass makes one dispatch's writes visible to the next; passes are
    /// ordered after all earlier work.
    @Test func barriersOrderDependentDispatches() throws {
        var device = try makeDevice()
        let iota = try device.makeComputePipeline("iota")
        let reverse = try device.makeComputePipeline("reverse_copy")
        let scale = try device.makeComputePipeline("scale_add")
        let count = 4096
        let source = try device.makeBuffer(
            BufferDescriptor("source", size: count * 4, usage: .gpuOnly))
        let destination = try device.makeBuffer(
            BufferDescriptor("destination", size: count * 4, usage: .readback))
        device.frame { frame in
            frame.compute("produce_consume") { pass in
                pass.setConstants(UInt32(count), at: 1)
                pass.dispatch(
                    iota.handle, ArgumentTable().buffer(source.handle, at: 0),
                    threads: SIMD3(UInt32(count), 1, 1), groupSize: SIMD3(64, 1, 1))
                pass.barrier()
                pass.dispatch(
                    reverse.handle,
                    ArgumentTable().buffer(source.handle, at: 0).buffer(destination.handle, at: 2),
                    threads: SIMD3(UInt32(count), 1, 1), groupSize: SIMD3(64, 1, 1))
            }
            // A second pass consumes the first's output with no explicit barrier.
            frame.compute("next_pass") { pass in
                pass.setConstants(Params(count: UInt32(count), mul: 2, add: 1), at: 1)
                pass.dispatch(
                    scale.handle, ArgumentTable().buffer(destination.handle, at: 0),
                    threads: SIMD3(UInt32(count), 1, 1), groupSize: SIMD3(64, 1, 1))
            }
        }
        let out = readBack(&device, destination, count: count, as: UInt32.self, zero: 0)
        #expect(out == (0..<count).map { UInt32((count - 1 - $0) * 2 + 1) })
    }

    @Test func indirectDispatch() throws {
        var device = try makeDevice()
        let writeArgs = try device.makeComputePipeline("write_dispatch_args")
        let iota = try device.makeComputePipeline("iota")
        let count = 1000
        let arguments = try device.makeBuffer(BufferDescriptor("args", size: 16, usage: .gpuOnly))
        let data = try device.makeBuffer(BufferDescriptor("data", size: count * 4))
        let poison = [UInt32](repeating: .max, count: count)
        device.write(poison.span, to: data, offset: 0)
        device.frame { frame in
            frame.compute("indirect") { pass in
                pass.setConstants(UInt32(count), at: 1)
                pass.dispatch(
                    writeArgs.handle, ArgumentTable().buffer(arguments.handle, at: 0),
                    threads: SIMD3(1, 1, 1), groupSize: SIMD3(1, 1, 1))
                pass.barrier()
                pass.dispatchIndirect(
                    iota.handle, ArgumentTable().buffer(data.handle, at: 0),
                    arguments: arguments.handle, groupSize: SIMD3(64, 1, 1))
            }
        }
        #expect(
            readBack(&device, data, count: count, as: UInt32.self, zero: 0)
                == (0..<count).map { UInt32($0) })
        #expect(readBack(&device, arguments, count: 3, as: UInt32.self, zero: 0) == [16, 1, 1])
    }

    @Test(arguments: [false, true]) func renderPass(mesh: Bool) throws {
        var device = try makeDevice()
        let width = 16
        let height = 8
        let target = try device.makeTexture(
            TextureDescriptor(
                "target", width: width, height: height, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        let pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "solid", vertexEntry: "fullscreen", fragmentEntry: "solid",
                colorFormats: [.rgba16Float],
                mesh: mesh ? MeshStages(meshEntry: "fullscreen_mesh") : nil))
        let read = try device.makeComputePipeline("read_texture")
        let out = try device.makeBuffer(
            BufferDescriptor("texels", size: width * height * 16, usage: .readback))
        let color = SIMD4<Float>(0.25, 0.5, 0.75, 1)
        device.frame { frame in
            frame.render(
                "fill",
                RenderPassDescriptor(
                    width: width, height: height,
                    colors: [ColorAttachment(target.handle, load: .clear(.zero))])
            ) { pass in
                // Left half only: the viewport restricts the draw.
                pass.setViewport(x: 0, y: 0, width: width / 2, height: height)
                pass.setConstants(color, stage: .fragment, at: 0)
                if mesh {
                    pass.drawMesh(
                        pipeline.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                        threadgroups: SIMD3(1, 1, 1), objectThreads: SIMD3(1, 1, 1),
                        meshThreads: SIMD3(32, 1, 1))
                } else {
                    pass.draw(
                        pipeline.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                        vertexCount: 3)
                }
            }
            frame.compute("read_back") { pass in
                pass.dispatch2D(
                    read.handle,
                    ArgumentTable().texture(target.handle, at: 0).buffer(out.handle, at: 0),
                    width: width, height: height)
            }
        }
        let texels = readBack(
            &device, out, count: width * height, as: SIMD4<Float>.self, zero: .zero)
        for y in 0..<height {
            for x in 0..<width {
                #expect(texels[y * width + x] == (x < width / 2 ? color : .zero), "texel \(x),\(y)")
            }
        }
    }

    @Test func textureUploadCopyAndBindlessTable() throws {
        var device = try makeDevice()
        var textures = UniqueArray<GPUTexture>()
        for i in 0..<4 {
            let texture = try device.makeTexture(
                TextureDescriptor(
                    "entry_\(i)", width: 2, height: 2, format: .rgba8Unorm, usage: .sampled,
                    cpuAccess: true))
            let texel: [UInt8] = [UInt8(i * 60), 255, 0, 255]
            let texels = (0..<4).flatMap { _ in texel }
            device.write(texels.span.bytes, to: texture, slice: 0, mip: 0)
            textures.append(texture)
        }
        // Entry 3 is a GPU copy of a separate texture.
        let copySource = try device.makeTexture(
            TextureDescriptor(
                "copy_source", width: 2, height: 2, format: .rgba8Unorm, usage: .sampled,
                cpuAccess: true))
        let grey = [UInt8](repeating: 128, count: 16)
        device.write(grey.span.bytes, to: copySource, slice: 0, mip: 0)
        let copy = try device.makeTexture(
            TextureDescriptor("copy", width: 2, height: 2, format: .rgba8Unorm, usage: .sampled))

        let table = try device.makeTextureTable("table", capacity: 4)
        for i in 0..<3 { device.setEntry(i, of: table, to: textures[i].handle) }
        device.setEntry(3, of: table, to: copy.handle)
        let read = try device.makeComputePipeline("read_table")
        let out = try device.makeBuffer(BufferDescriptor("out", size: 4 * 16, usage: .readback))
        device.frame { frame in
            frame.compute("copy") { pass in pass.copy(copySource.handle, to: copy.handle) }
            frame.compute("read_table") { pass in
                pass.dispatch(
                    read.handle,
                    ArgumentTable().textureTable(table.handle, at: 0).buffer(out.handle, at: 1),
                    threads: SIMD3(4, 1, 1), groupSize: SIMD3(4, 1, 1))
            }
        }
        let texels = readBack(&device, out, count: 4, as: SIMD4<Float>.self, zero: .zero)
        for i in 0..<3 {
            #expect(abs(texels[i].x - Float(i * 60) / 255) < 1e-3 && texels[i].y == 1)
        }
        #expect(abs(texels[3].x - 128 / 255) < 1e-3)
    }

    @Test func samplersAndMipViews() throws {
        var device = try makeDevice()
        let texture = try device.makeTexture(
            TextureDescriptor(
                "mips", width: 4, height: 4, format: .r32Float, usage: .sampled, cpuAccess: true,
                mipLevels: 3))
        let mip0 = [Float](repeating: 1, count: 16)
        let mip1 = [Float](repeating: 2, count: 4)
        let mip2: [Float] = [3]
        device.write(mip0.span.bytes, to: texture, slice: 0, mip: 0)
        device.write(mip1.span.bytes, to: texture, slice: 0, mip: 1)
        device.write(mip2.span.bytes, to: texture, slice: 0, mip: 2)
        let view = try device.makeView(of: texture, slice: 0, mip: 1)
        #expect(view.info.width == 2 && view.info.mipLevels == 1)
        let sampler = try device.makeSampler(
            SamplerDescriptor(filter: .linear, address: .clampToEdge))
        let pipeline = try device.makeComputePipeline("sample_with")
        let out = try device.makeBuffer(BufferDescriptor("out", size: 16, usage: .readback))
        device.frame { frame in
            frame.compute("sample") { pass in
                pass.dispatch(
                    pipeline.handle,
                    ArgumentTable().texture(view.handle, at: 0).sampler(sampler.handle, at: 0)
                        .buffer(out.handle, at: 0),
                    threads: SIMD3(1, 1, 1), groupSize: SIMD3(1, 1, 1))
            }
        }
        #expect(readBack(&device, out, count: 1, as: SIMD4<Float>.self, zero: .zero)[0].x == 2)
    }

    /// A resource whose owner is dropped while a frame uses it stays alive until the device's
    /// timeline shows that frame complete, then is released.
    @Test func droppedOwnerOutlivesItsFrame() throws {
        var device = try makeDevice()
        let pipeline = try device.makeComputePipeline("iota")
        let baseline = device.liveBufferCount
        let owner = try device.makeBuffer(BufferDescriptor("transient", size: 1 << 20))
        let handle = owner.handle
        var buffer: GPUBuffer? = owner
        #expect(device.liveBufferCount == baseline + 1)
        device.frame { frame in
            frame.compute("use") { pass in
                pass.setConstants(UInt32(1 << 18), at: 1)
                pass.dispatch(
                    pipeline.handle, ArgumentTable().buffer(handle, at: 0),
                    threads: SIMD3(1 << 18, 1, 1), groupSize: SIMD3(64, 1, 1))
            }
            _ = buffer.take()  // the owner dies while the frame is still being recorded
        }
        // Release happens only in beginFrame / waitIdle, after the timeline passes the frame.
        #expect(device.pendingReleaseCount == 1)
        #expect(device.liveBufferCount == baseline + 1)
        device.waitIdle()
        #expect(device.pendingReleaseCount == 0)
        #expect(device.liveBufferCount == baseline)
    }

    /// Binding a handle whose resource has been released traps instead of reaching whatever
    /// reuses the slot.
    @Test func staleHandleTraps() async {
        await #expect(processExitsWith: .failure) {
            var device = try MetalDevice(shaders: .source(testShaders))
            let pipeline = try device.makeComputePipeline("iota")
            let buffer = try device.makeBuffer(BufferDescriptor("gone", size: 64))
            let stale = buffer.handle
            _ = consume buffer
            device.waitIdle()
            // The slot is reused by a new buffer with a new generation.
            let replacement = try device.makeBuffer(BufferDescriptor("replacement", size: 64))
            #expect(replacement.handle.index == stale.index)
            device.frame { frame in
                frame.compute("stale") { pass in
                    pass.dispatch(
                        pipeline.handle, ArgumentTable().buffer(stale, at: 0),
                        threads: SIMD3(1, 1, 1), groupSize: SIMD3(1, 1, 1))
                }
            }
        }
    }

    @Test func timestampsResolveIntoPassTimings() throws {
        var device = try makeDevice()
        let pipeline = try device.makeComputePipeline("iota")
        let buffer = try device.makeBuffer(BufferDescriptor("work", size: 4 << 20, usage: .gpuOnly))
        for _ in 0..<5 {
            device.frame { frame in
                frame.compute("timed") { pass in
                    pass.timestamp("start")
                    pass.setConstants(UInt32(1 << 20), at: 1)
                    pass.dispatch(
                        pipeline.handle, ArgumentTable().buffer(buffer.handle, at: 0),
                        threads: SIMD3(1 << 20, 1, 1), groupSize: SIMD3(64, 1, 1))
                    pass.timestamp("iota")
                }
            }
        }
        // Frame 5 reused frame 2's slot and resolved its timestamps.
        #expect(device.resolvedTimestampFrame == 2)
        #expect(device.resolvedTimestamps.count == 2)
        #expect(device.passTimings.count == 1)
        #expect(device.passTimings[0].label.description == "iota")
        #expect(device.passTimings[0].milliseconds >= 0 && device.passTimings[0].milliseconds < 100)
        #expect(device.resolvedTimestamps[1].ticks >= device.resolvedTimestamps[0].ticks)
        #expect(device.gpuClockNow() >= device.resolvedTimestamps[1].ticks)
        #expect(device.timestampFrequency > 0)
    }

    @Test func frameStatsReportGPUTime() async throws {
        var device = try makeDevice()
        let pipeline = try device.makeComputePipeline("iota")
        let buffer = try device.makeBuffer(BufferDescriptor("work", size: 4 << 20, usage: .gpuOnly))
        device.frame { frame in
            frame.compute("work") { pass in
                pass.setConstants(UInt32(1 << 20), at: 1)
                pass.dispatch(
                    pipeline.handle, ArgumentTable().buffer(buffer.handle, at: 0),
                    threads: SIMD3(1 << 20, 1, 1), groupSize: SIMD3(64, 1, 1))
            }
        }
        device.waitIdle()
        // The feedback handler runs on Metal's completion thread, shortly after completion.
        var waited = 0
        while device.lastFrameStats.gpuMilliseconds == 0 && waited < 100 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        #expect(device.lastFrameStats.gpuMilliseconds > 0)
    }
}
#endif
