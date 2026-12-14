// Encoding allocates nothing: counted with libmalloc's `malloc_logger` hook (the one malloc
// stack logging uses), restricted to the encoding thread. Allocations made inside Apple's GPU
// driver (AGX / IOGPU: command-memory growth it manages itself) are counted separately; every
// other allocation on the thread is the engine's or the Swift runtime's, and must not happen.

#if canImport(Metal)
import Darwin
import EngineGPU
import EngineGPUMetal
import Synchronization
import Testing

typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

let allocations = Atomic<Int>(0)
let driverAllocations = Atomic<Int>(0)
let countedThread = Atomic<UInt>(0)

/// MALLOC_LOG_TYPE_ALLOCATE: set for malloc, calloc, valloc and the allocating half of realloc.
let mallocLogTypeAllocate: UInt32 = 2

/// Whether the current call stack passes through the GPU driver's images.
func calledFromDriver() -> Bool {
    withUnsafeTemporaryAllocation(of: UnsafeMutableRawPointer?.self, capacity: 24) { frames in
        let count = Int(unsafe backtrace(frames.baseAddress!, 24))
        for i in 0..<count {
            var info = unsafe Dl_info()
            guard unsafe dladdr(frames[i], &info) != 0, let path = unsafe info.dli_fname else {
                continue
            }
            if unsafe (strstr(path, "/AGXMetal") != nil || strstr(path, "/IOGPU.framework/") != nil)
            {
                return true
            }
        }
        return false
    }
}

let countingLogger: MallocLogger = { type, _, _, _, _, _ in
    guard type & mallocLogTypeAllocate != 0,
        countedThread.load(ordering: .relaxed) == UInt(bitPattern: unsafe pthread_self())
    else { return }
    // Stack inspection can instantiate Swift metadata and re-enter malloc
    // while the runtime holds the metadata cache lock. Ignore allocations
    // made by the observer itself. Only this thread can pass the guard.
    countedThread.store(0, ordering: .relaxed)
    defer { countedThread.store(UInt(bitPattern: unsafe pthread_self()), ordering: .relaxed) }
    if calledFromDriver() {
        driverAllocations.add(1, ordering: .relaxed)
    } else {
        allocations.add(1, ordering: .relaxed)
    }
}

/// Runs `body` with every allocation on this thread counted: (outside the driver, inside it).
func countingAllocations(_ body: () -> Void) -> (engine: Int, driver: Int) {
    guard let symbol = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else {
        Issue.record("malloc_logger is not exported")
        return (-1, -1)
    }
    let hook = unsafe symbol.assumingMemoryBound(to: MallocLogger?.self)
    allocations.store(0, ordering: .relaxed)
    driverAllocations.store(0, ordering: .relaxed)
    countedThread.store(UInt(bitPattern: unsafe pthread_self()), ordering: .relaxed)
    unsafe hook.pointee = countingLogger
    body()
    unsafe hook.pointee = nil
    countedThread.store(0, ordering: .relaxed)
    return (allocations.load(ordering: .relaxed), driverAllocations.load(ordering: .relaxed))
}

final class Probe {
    var value = 0
}

/// Optimized builds only. Unoptimized code allocates accessor-coroutine frames and generic boxes
/// on every call, which says nothing about the shipped engine.
@Suite(
    .serialized,
    .enabled(if: isOptimized, "allocation-free encoding is a property of optimized builds"))
struct AllocationTests {
    @Test func counterSeesAllocations() {
        var kept: [Probe] = []
        let count = countingAllocations {
            kept.append(Probe())
        }
        #expect(count.engine >= 1, "the malloc_logger hook must observe a class allocation")
        #expect(kept.count == 1)
    }

    @Test func encodingAllocatesNothing() throws {
        var device = try MetalDevice(shaders: .source(testShaders))
        let scale = try device.makeComputePipeline("scale_add")
        let solid = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "solid", vertexEntry: "fullscreen", fragmentEntry: "solid",
                colorFormats: [.rgba16Float]))
        let a = try device.makeBuffer(BufferDescriptor("a", size: 4096))
        let b = try device.makeBuffer(BufferDescriptor("b", size: 4096))
        let target = try device.makeTexture(
            TextureDescriptor(
                "target", width: 8, height: 8, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        let constants: [UInt32] = [1, 2, 3, 4, 5, 6, 7, 8]
        let (scaleHandle, solidHandle, aHandle, bHandle, targetHandle) = (
            scale.handle, solid.handle, a.handle, b.handle, target.handle
        )
        // The forward renderer's pass shape: 4× MSAA colour and depth-stencil, resolved on store,
        // with stencil-tested, scissored and indexed draws.
        let masked = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "masked", vertexEntry: "fullscreen", fragmentEntry: "solid",
                colorFormats: [.rgba16Float], blend: .over,
                depthStencil: DepthStencilState(
                    compare: .lessEqual, write: true,
                    stencil: StencilState(compare: .equal, reference: 0)),
                cullBack: true, sampleCount: 4))
        let msaaColor = try device.makeTexture(
            TextureDescriptor(
                "msaa_color", width: 8, height: 8, format: .rgba16Float, usage: .renderTarget,
                sampleCount: 4))
        let msaaDepth = try device.makeTexture(
            TextureDescriptor(
                "msaa_depth", width: 8, height: 8, format: .depth32FloatStencil8,
                usage: .renderTarget, sampleCount: 4))
        let indices = try device.makeBuffer(BufferDescriptor("indices", size: 8))
        let indexValues: [UInt16] = [0, 1, 2, 0]
        device.write(indexValues.span, to: indices, offset: 0)
        let (maskedHandle, msaaColorHandle, msaaDepthHandle, indicesHandle) = (
            masked.handle, msaaColor.handle, msaaDepth.handle, indices.handle
        )

        var computeAllocations = (engine: 0, driver: 0)
        var renderAllocations = (engine: 0, driver: 0)
        var msaaAllocations = (engine: 0, driver: 0)
        // Frames 1–3 grow each frame slot's command memory (Metal's driver allocates as a fresh
        // command allocator fills, then reuses it after reset); frame 4 is counted.
        for frameIndex in 1...4 {
            let counted = frameIndex == 4
            device.frame { frame in
                frame.compute("encode") { pass in
                    pass.timestamp("start")
                    if counted {
                        computeAllocations = countingAllocations {
                            dispatches(&pass, scaleHandle, aHandle, bHandle, constants)
                        }
                    } else {
                        dispatches(&pass, scaleHandle, aHandle, bHandle, constants)
                    }
                    pass.timestamp("dispatches")
                }
                frame.render(
                    "draw",
                    RenderPassDescriptor(
                        width: 8, height: 8,
                        colors: [ColorAttachment(targetHandle, load: .clear(.zero))])
                ) { pass in
                    if counted {
                        renderAllocations = countingAllocations { draws(&pass, solidHandle) }
                    } else {
                        draws(&pass, solidHandle)
                    }
                }
                frame.render(
                    "msaa",
                    RenderPassDescriptor(
                        width: 8, height: 8,
                        colors: [
                            ColorAttachment(
                                msaaColorHandle, load: .clear(.zero), store: false,
                                resolve: targetHandle)
                        ],
                        depth: DepthAttachment(
                            msaaDepthHandle, clear: 1, stencilClear: 0, store: false))
                ) { pass in
                    if counted {
                        msaaAllocations = countingAllocations {
                            maskedDraws(&pass, maskedHandle, indicesHandle)
                        }
                    } else {
                        maskedDraws(&pass, maskedHandle, indicesHandle)
                    }
                }
            }
        }
        device.waitIdle()
        #expect(
            computeAllocations.engine == 0,
            "1000 compute dispatches allocated \(computeAllocations.engine) times")
        #expect(
            renderAllocations.engine == 0, "1000 draws allocated \(renderAllocations.engine) times")
        #expect(
            msaaAllocations.engine == 0,
            "1000 MSAA stencil draws allocated \(msaaAllocations.engine) times")
        // The driver's own growth stays incidental: a handful per thousand commands at most.
        #expect(
            computeAllocations.driver + renderAllocations.driver + msaaAllocations.driver <= 12,
            "driver: \(computeAllocations.driver) + \(renderAllocations.driver) + \(msaaAllocations.driver) allocations"
        )
    }
}

func dispatches(
    _ pass: inout ComputeEncoder<MetalDevice>, _ pipeline: ComputePipelineHandle, _ a: BufferHandle,
    _ b: BufferHandle,
    _ constants: [UInt32]
) {
    for i in 0..<1000 {
        pass.setConstants(Params(count: 1024, mul: 1, add: UInt32(i)), at: 1)
        pass.setConstants(constants.span, at: 3)
        pass.dispatch(
            pipeline, ArgumentTable().buffer(i % 2 == 0 ? a : b, at: 0),
            threads: SIMD3(1024, 1, 1), groupSize: SIMD3(64, 1, 1))
        pass.barrier()
    }
}

func draws(_ pass: inout RenderEncoder<MetalDevice>, _ pipeline: RenderPipelineHandle) {
    for i in 0..<1000 {
        pass.setViewport(x: i % 4, y: 0, width: 4, height: 4)
        pass.setConstants(SIMD4<Float>(Float(i), 0, 0, 1), stage: .fragment, at: 0)
        pass.draw(pipeline, geometry: ArgumentTable(), fragment: ArgumentTable(), vertexCount: 3)
    }
}

func maskedDraws(
    _ pass: inout RenderEncoder<MetalDevice>, _ pipeline: RenderPipelineHandle,
    _ indices: BufferHandle
) {
    for i in 0..<1000 {
        pass.setScissor(x: i % 4, y: i % 3, width: 4, height: 4)
        pass.setFrontFace(i % 2 == 0 ? .counterClockwise : .clockwise)
        pass.setConstants(SIMD4<Float>(Float(i), 0, 0, 0.5), stage: .fragment, at: 0)
        if i % 2 == 0 {
            pass.draw(
                pipeline, geometry: ArgumentTable(), fragment: ArgumentTable(), vertexCount: 3)
        } else {
            pass.drawIndexed(
                pipeline, geometry: ArgumentTable(), fragment: ArgumentTable(),
                indices: indices, indexType: .uint16, indexCount: 3)
        }
    }
}

#if DEBUG
let isOptimized = false
#else
let isOptimized = true
#endif
#endif
