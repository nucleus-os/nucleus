// The classic forward renderer's raster state (Homo Infinitus Homo Infinitus docs/CUTAWAY.md, phase 8): multisampled targets
// and their resolve, stencil, scissor, winding, lines, cube faces as render targets, mip
// generation, separate colour and alpha blending, level copies, texture readback into a buffer,
// direct indexed draws, and a device over an existing MTLDevice.

#if canImport(Metal)
import EngineGPU
import EngineGPUMetal
import Metal
import Testing

func makeRasterDevice() throws -> MetalDevice {
    try MetalDevice(shaders: .source(rasterShaders))
}

/// Clip-space vertices of the triangle below the target's top-left to bottom-right diagonal
/// (counter-clockwise), at depth `z`. On a square target it covers pixel (x, y) wholly when
/// x < y, partly when x == y, and not at all when x > y.
func lowerLeftTriangle(z: Float) -> [SIMD4<Float>] {
    [SIMD4(-1, -1, z, 1), SIMD4(1, -1, z, 1), SIMD4(-1, 1, z, 1)]
}

/// Reads an RGBA colour texture back as floats, in a frame of its own.
func readTexels(_ device: inout MetalDevice, _ texture: TextureHandle, width: Int, height: Int)
    throws -> [SIMD4<Float>]
{
    let read = try device.makeComputePipeline("read_texture")
    let out = try device.makeBuffer(
        BufferDescriptor("texels", size: width * height * 16, usage: .readback))
    device.frame { frame in
        frame.compute("read_back") { pass in
            pass.dispatch2D(
                read.handle, ArgumentTable().texture(texture, at: 0).buffer(out.handle, at: 0),
                width: width, height: height)
        }
    }
    return readBack(&device, out, count: width * height, as: SIMD4<Float>.self, zero: .zero)
}

func nearly(_ a: SIMD4<Float>, _ b: SIMD4<Float>, tolerance: Float = 1e-3) -> Bool {
    (0..<4).allSatisfy { abs(a[$0] - b[$0]) <= tolerance }
}

@Suite(.serialized) struct RasterStateTests {
    /// A 4× multisampled pass resolves colour as each pixel's sample average and depth as its
    /// sample 0: pixels the triangle's edge crosses come out partly covered.
    @Test func multisampledTargetsResolve() throws {
        var device = try makeRasterDevice()
        let size = 8
        let color = try device.makeTexture(
            TextureDescriptor(
                "msaa_color", width: size, height: size, format: .rgba16Float, usage: .renderTarget,
                sampleCount: 4))
        let depth = try device.makeTexture(
            TextureDescriptor(
                "msaa_depth", width: size, height: size, format: .depth32FloatStencil8,
                usage: .renderTarget, sampleCount: 4))
        let resolvedColor = try device.makeTexture(
            TextureDescriptor(
                "resolved_color", width: size, height: size, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        let resolvedDepth = try device.makeTexture(
            TextureDescriptor(
                "resolved_depth", width: size, height: size, format: .depth32FloatStencil8,
                usage: [.renderTarget, .sampled]))
        #expect(color.info.sampleCount == 4)
        let pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "msaa", vertexEntry: "positioned", fragmentEntry: "solid",
                colorFormats: [.rgba16Float],
                depthStencil: DepthStencilState(compare: .less, write: true), sampleCount: 4))
        let readDepth = try device.makeComputePipeline("read_depth")
        let depths = try device.makeBuffer(
            BufferDescriptor("depths", size: size * size * 4, usage: .readback))
        let value = SIMD4<Float>(0.5, 1, 0.25, 1)
        let triangle = lowerLeftTriangle(z: 0.5)
        device.frame { frame in
            frame.render(
                "msaa",
                RenderPassDescriptor(
                    width: size, height: size,
                    colors: [
                        ColorAttachment(
                            color.handle, load: .clear(.zero), store: false,
                            resolve: resolvedColor.handle)
                    ],
                    depth: DepthAttachment(
                        depth.handle, clear: 1, stencilClear: 0, store: false,
                        resolve: resolvedDepth.handle))
            ) { pass in
                pass.setConstants(triangle.span, stage: .geometry, at: 0)
                pass.setConstants(value, stage: .fragment, at: 0)
                pass.draw(
                    pipeline.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                    vertexCount: 3)
            }
            frame.compute("read_depth") { pass in
                pass.dispatch2D(
                    readDepth.handle,
                    ArgumentTable().texture(resolvedDepth.handle, at: 0).buffer(
                        depths.handle, at: 0),
                    width: size, height: size)
            }
        }
        let texels = try readTexels(&device, resolvedColor.handle, width: size, height: size)
        let depthValues = readBack(&device, depths, count: size * size, as: Float.self, zero: -1)
        for y in 0..<size {
            for x in 0..<size {
                let texel = texels[y * size + x]
                if x < y {
                    #expect(nearly(texel, value), "covered texel \(x),\(y): \(texel)")
                    #expect(depthValues[y * size + x] == 0.5, "covered depth \(x),\(y)")
                } else if x > y {
                    #expect(texel == .zero, "empty texel \(x),\(y): \(texel)")
                    #expect(depthValues[y * size + x] == 1, "empty depth \(x),\(y)")
                } else {
                    #expect(
                        texel.x > 0.05 && texel.x < value.x - 0.05,
                        "edge texel \(x),\(y) is a partial average: \(texel)")
                }
            }
        }
    }

    /// A draw that writes no colour marks stencil; a later draw testing it is confined to the mark.
    @Test func stencilMasksLaterDraws() throws {
        var device = try makeRasterDevice()
        let width = 8
        let height = 4
        let target = try device.makeTexture(
            TextureDescriptor(
                "target", width: width, height: height, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        let depthStencil = try device.makeTexture(
            TextureDescriptor(
                "depth_stencil", width: width, height: height, format: .depth32FloatStencil8,
                usage: .renderTarget))
        let mark = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "mark", vertexEntry: "fullscreen", fragmentEntry: "solid",
                colorFormats: [.rgba16Float],
                blend: BlendState.opaque.writing([]),
                depthStencil: DepthStencilState(
                    compare: .always, write: false,
                    stencil: StencilState(compare: .always, pass: .replace, reference: 1))))
        let masked = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "masked", vertexEntry: "fullscreen", fragmentEntry: "solid",
                colorFormats: [.rgba16Float],
                depthStencil: DepthStencilState(
                    compare: .always, write: false,
                    stencil: StencilState(compare: .equal, reference: 1))))
        let value = SIMD4<Float>(0.25, 0.75, 0.5, 1)
        device.frame { frame in
            frame.render(
                "stencil",
                RenderPassDescriptor(
                    width: width, height: height,
                    colors: [ColorAttachment(target.handle, load: .clear(.zero))],
                    depth: DepthAttachment(
                        depthStencil.handle, clear: 1, stencilClear: 0, store: false))
            ) { pass in
                pass.setConstants(SIMD4<Float>(1, 0, 0, 1), stage: .fragment, at: 0)
                pass.setViewport(x: 0, y: 0, width: width / 2, height: height)
                pass.draw(
                    mark.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                    vertexCount: 3)
                pass.setViewport(x: 0, y: 0, width: width, height: height)
                pass.setConstants(value, stage: .fragment, at: 0)
                pass.draw(
                    masked.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                    vertexCount: 3)
            }
        }
        let texels = try readTexels(&device, target.handle, width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                #expect(texels[y * width + x] == (x < width / 2 ? value : .zero), "texel \(x),\(y)")
            }
        }
    }

    /// The scissor clips a draw without moving the viewport.
    @Test func scissorClipsDraws() throws {
        var device = try makeRasterDevice()
        let size = 8
        let target = try device.makeTexture(
            TextureDescriptor(
                "target", width: size, height: size, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        let pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "solid", vertexEntry: "fullscreen", fragmentEntry: "solid",
                colorFormats: [.rgba16Float]))
        let value = SIMD4<Float>(1, 0.5, 0, 1)
        device.frame { frame in
            frame.render(
                "scissor",
                RenderPassDescriptor(
                    width: size, height: size,
                    colors: [ColorAttachment(target.handle, load: .clear(.zero))])
            ) { pass in
                pass.setScissor(x: 2, y: 3, width: 4, height: 2)
                pass.setConstants(value, stage: .fragment, at: 0)
                pass.draw(
                    pipeline.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                    vertexCount: 3)
            }
        }
        let texels = try readTexels(&device, target.handle, width: size, height: size)
        for y in 0..<size {
            for x in 0..<size {
                let inside = (2..<6).contains(x) && (3..<5).contains(y)
                #expect(texels[y * size + x] == (inside ? value : .zero), "texel \(x),\(y)")
            }
        }
    }

    /// A line primitive through one row's pixel centres colours that row only.
    @Test func linesRasterizeOneRow() throws {
        var device = try makeRasterDevice()
        let size = 8
        let row = 3
        let target = try device.makeTexture(
            TextureDescriptor(
                "target", width: size, height: size, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        let pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "line", vertexEntry: "positioned", fragmentEntry: "solid",
                colorFormats: [.rgba16Float]))
        let y = 1 - Float(2 * row + 1) / Float(size)
        let line: [SIMD4<Float>] = [SIMD4(-1, y, 0, 1), SIMD4(1, y, 0, 1)]
        let value = SIMD4<Float>(0, 1, 1, 1)
        device.frame { frame in
            frame.render(
                "line",
                RenderPassDescriptor(
                    width: size, height: size,
                    colors: [ColorAttachment(target.handle, load: .clear(.zero))])
            ) { pass in
                pass.setConstants(line.span, stage: .geometry, at: 0)
                pass.setConstants(value, stage: .fragment, at: 0)
                pass.draw(
                    pipeline.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                    primitive: .line, vertexCount: 2)
            }
        }
        let texels = try readTexels(&device, target.handle, width: size, height: size)
        let lit = (0..<size).filter { texels[row * size + $0] == value }.count
        #expect(lit >= size - 1, "the line covers row \(row): \(lit) of \(size) pixels")
        for y in 0..<size where y != row {
            #expect(
                (0..<size).allSatisfy { texels[y * size + $0] == .zero }, "row \(y) stays clear")
        }
    }

    /// With clockwise faces in front, a back-culling pipeline culls the counter-clockwise
    /// full-screen triangle; switching back mid-pass draws it again.
    @Test func frontFaceWindingIsPerPassState() throws {
        var device = try makeRasterDevice()
        let width = 8
        let height = 4
        let target = try device.makeTexture(
            TextureDescriptor(
                "target", width: width, height: height, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        let culling = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "culling", vertexEntry: "fullscreen", fragmentEntry: "solid",
                colorFormats: [.rgba16Float], cullBack: true))
        let value = SIMD4<Float>(0.5, 0.5, 1, 1)
        device.frame { frame in
            frame.render(
                "winding",
                RenderPassDescriptor(
                    width: width, height: height,
                    colors: [ColorAttachment(target.handle, load: .clear(.zero))])
            ) { pass in
                pass.setConstants(SIMD4<Float>(1, 0, 0, 1), stage: .fragment, at: 0)
                pass.setFrontFace(.clockwise)
                pass.draw(
                    culling.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                    vertexCount: 3)
                pass.setFrontFace(.counterClockwise)
                pass.setViewport(x: 0, y: 0, width: width / 2, height: height)
                pass.setConstants(value, stage: .fragment, at: 0)
                pass.draw(
                    culling.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                    vertexCount: 3)
            }
        }
        let texels = try readTexels(&device, target.handle, width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                #expect(texels[y * width + x] == (x < width / 2 ? value : .zero), "texel \(x),\(y)")
            }
        }
    }

    /// Each face of a cube is a render target through a view of that face; generated mips keep
    /// each face's colour down the chain.
    @Test func cubeFacesRenderAndMipmap() throws {
        var device = try makeRasterDevice()
        let cube = try device.makeTexture(
            .cube(
                "cube", size: 4, mipLevels: 3, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        #expect(cube.info.dimension == .cube && cube.info.sliceCount == 6)
        var faces = UniqueArray<GPUTexture>()
        for face in 0..<6 { faces.append(try device.makeView(of: cube, slice: face, mip: 0)) }
        let faceColors: [SIMD4<Float>] = (0..<6).map {
            SIMD4(Float($0) / 8, 1 - Float($0) / 8, 0.5, 1)
        }
        let read = try device.makeComputePipeline("read_cube")
        let out = try device.makeBuffer(BufferDescriptor("faces", size: 6 * 16, usage: .readback))
        let cubeHandle = cube.handle
        device.frame { frame in
            for face in 0..<6 {
                frame.render(
                    "face",
                    RenderPassDescriptor(
                        width: 4, height: 4,
                        colors: [
                            ColorAttachment(faces[face].handle, load: .clear(faceColors[face]))
                        ])
                ) { _ in }
            }
            frame.compute("mips") { pass in pass.generateMipmaps(cubeHandle) }
            frame.compute("read_cube") { pass in
                pass.setConstants(UInt32(2), at: 0)
                pass.dispatch(
                    read.handle,
                    ArgumentTable().texture(cubeHandle, at: 0).buffer(out.handle, at: 1),
                    threads: SIMD3(6, 1, 1), groupSize: SIMD3(6, 1, 1))
            }
        }
        let sampled = readBack(&device, out, count: 6, as: SIMD4<Float>.self, zero: .zero)
        for face in 0..<6 {
            #expect(
                nearly(sampled[face], faceColors[face]), "face \(face) at mip 2: \(sampled[face])")
        }
    }

    /// Separate colour and alpha equations: the reference's straight-alpha "over".
    @Test func overBlendsColorAndAlphaSeparately() throws {
        var device = try makeRasterDevice()
        let target = try device.makeTexture(
            TextureDescriptor(
                "target", width: 4, height: 4, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        let pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "over", vertexEntry: "fullscreen", fragmentEntry: "solid",
                colorFormats: [.rgba16Float], blend: .over))
        device.frame { frame in
            frame.render(
                "over",
                RenderPassDescriptor(
                    width: 4, height: 4,
                    colors: [ColorAttachment(target.handle, load: .clear(SIMD4(0, 0, 1, 0.5)))])
            ) { pass in
                pass.setConstants(SIMD4<Float>(1, 0, 0, 0.25), stage: .fragment, at: 0)
                pass.draw(
                    pipeline.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                    vertexCount: 3)
            }
        }
        let texel = try readTexels(&device, target.handle, width: 4, height: 4)[5]
        // Colour: (1, 0, 0) × 0.25 + (0, 0, 1) × 0.75. Alpha: 0.25 + 0.5 × 0.75.
        #expect(nearly(texel, SIMD4(0.25, 0, 0.75, 0.625)), "\(texel)")
    }

    /// A level copy into a cube face, then a rectangle of that face read back into a buffer,
    /// rows tightly packed.
    @Test func levelCopyAndRegionReadback() throws {
        var device = try makeRasterDevice()
        let size = 8
        let source = try device.makeTexture(
            TextureDescriptor(
                "source", width: size, height: size, format: .rgba8Unorm,
                usage: [.renderTarget, .sampled]))
        let cube = try device.makeTexture(
            .cube("cube", size: size, format: .rgba8Unorm, usage: .sampled))
        let pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "solid", vertexEntry: "fullscreen", fragmentEntry: "solid",
                colorFormats: [.rgba8Unorm]))
        let region = TextureRegion(x: 2, y: 1, width: 4, height: 2)
        let rowBytes = TextureFormat.rgba8Unorm.rowBytes(width: region.width)
        let out = try device.makeBuffer(
            BufferDescriptor("pixels", size: 16 + rowBytes * region.height, usage: .readback))
        let (sourceHandle, cubeHandle, outHandle) = (source.handle, cube.handle, out.handle)
        device.frame { frame in
            frame.render(
                "left_red",
                RenderPassDescriptor(
                    width: size, height: size,
                    colors: [ColorAttachment(sourceHandle, load: .clear(SIMD4(0, 0, 0, 1)))])
            ) { pass in
                pass.setViewport(x: 0, y: 0, width: size / 2, height: size)
                pass.setConstants(SIMD4<Float>(1, 0, 0, 1), stage: .fragment, at: 0)
                pass.draw(
                    pipeline.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                    vertexCount: 3)
            }
            frame.compute("copy_and_read") { pass in
                pass.copy(sourceHandle, slice: 0, mip: 0, to: cubeHandle, slice: 3, mip: 0)
                pass.barrier(after: .transfer, before: .transfer)
                pass.copy(cubeHandle, slice: 3, region: region, to: outHandle, offset: 16)
            }
        }
        let bytes = readBack(
            &device, out, count: 16 + rowBytes * region.height, as: UInt8.self, zero: 0)
        for row in 0..<region.height {
            for column in 0..<region.width {
                let offset = 16 + row * rowBytes + column * 4
                let expected: [UInt8] =
                    region.x + column < size / 2 ? [255, 0, 0, 255] : [0, 0, 0, 255]
                #expect(
                    Array(bytes[offset..<offset + 4]) == expected,
                    "pixel \(region.x + column),\(region.y + row)")
            }
        }
        #expect(bytes[0..<16].allSatisfy { $0 == 0 }, "bytes before the offset stay untouched")
    }

    /// Indexed draws with 16- and 32-bit indices, a first index and a base vertex: two
    /// triangles covering the left half.
    @Test(arguments: [IndexType.uint16, .uint32]) func indexedDraws(indexType: IndexType) throws {
        var device = try makeRasterDevice()
        let width = 8
        let height = 4
        let target = try device.makeTexture(
            TextureDescriptor(
                "target", width: width, height: height, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        let pipeline = try device.makeRenderPipeline(
            RenderPipelineDescriptor(
                "indexed", vertexEntry: "positioned", fragmentEntry: "solid",
                colorFormats: [.rgba16Float]))
        // Vertex 0 is unused: the base vertex skips it. Indices 0–2 are skipped by firstIndex.
        let positions: [SIMD4<Float>] = [
            SIMD4(5, 5, 0, 1), SIMD4(-1, -1, 0, 1), SIMD4(0, -1, 0, 1), SIMD4(-1, 1, 0, 1),
            SIMD4(0, 1, 0, 1),
        ]
        let indexValues = [7, 7, 7, 0, 1, 2, 2, 1, 3]
        let indices = try device.makeBuffer(
            BufferDescriptor("indices", size: indexValues.count * indexType.size))
        if indexType == .uint16 {
            let values = indexValues.map { UInt16($0) }
            device.write(values.span, to: indices, offset: 0)
        } else {
            let values = indexValues.map { UInt32($0) }
            device.write(values.span, to: indices, offset: 0)
        }
        let value = SIMD4<Float>(0.75, 0.25, 0.5, 1)
        device.frame { frame in
            frame.render(
                "indexed",
                RenderPassDescriptor(
                    width: width, height: height,
                    colors: [ColorAttachment(target.handle, load: .clear(.zero))])
            ) { pass in
                pass.setConstants(positions.span, stage: .geometry, at: 0)
                pass.setConstants(value, stage: .fragment, at: 0)
                pass.drawIndexed(
                    pipeline.handle, geometry: ArgumentTable(), fragment: ArgumentTable(),
                    indices: indices.handle, indexType: indexType, indexCount: 6, firstIndex: 3,
                    baseVertex: 1)
            }
        }
        let texels = try readTexels(&device, target.handle, width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                #expect(texels[y * width + x] == (x < width / 2 ? value : .zero), "texel \(x),\(y)")
            }
        }
    }

    /// A device over an MTLDevice the caller already has (the UI renderer's) uses that device.
    @Test func deviceOverAnExistingMetalDevice() throws {
        let metal = try #require(MTLCreateSystemDefaultDevice())
        var device = try MetalDevice(device: metal, shaders: .source(rasterShaders))
        #expect((device.device as AnyObject) === (metal as AnyObject))
        #expect(device.adapterName == metal.name)
        let target = try device.makeTexture(
            TextureDescriptor(
                "target", width: 2, height: 2, format: .rgba16Float,
                usage: [.renderTarget, .sampled]))
        device.frame { frame in
            frame.render(
                "clear",
                RenderPassDescriptor(
                    width: 2, height: 2,
                    colors: [ColorAttachment(target.handle, load: .clear(SIMD4(0, 1, 0, 1)))])
            ) { _ in }
        }
        #expect(
            try readTexels(&device, target.handle, width: 2, height: 2)
                == [SIMD4<Float>](repeating: SIMD4(0, 1, 0, 1), count: 4))
    }
}
#endif
