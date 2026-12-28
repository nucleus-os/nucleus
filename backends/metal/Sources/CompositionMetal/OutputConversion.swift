internal import FrameExecution
internal import Metal

/// Immutable for the lifetime of an output preference. The command buffer
/// retains the tables across replacement. Each row is a Swift/MSL float4.
package final class OutputConversion {
    struct Values: BitwiseCopyable {
        let red, green, blue: SIMD4<Float>
        let exponent, knee, headroom, levels: Float
        let curveSize, cubeSize, rampSize, encoding: UInt32
    }

    let values: Values
    let tables: [any MTLTexture]

    init(
        _ parameters: FinalPassParameters, tables images: FinalPassParameters.Tables,
        unused: any MTLTexture
    ) throws {
        let matrix = parameters.matrix
        func row(_ i: Int) -> SIMD4<Float> {
            SIMD4(matrix[i], matrix[i + 1], matrix[i + 2], 0)
        }
        let program = parameters.program
        values = Values(
            red: row(0), green: row(3), blue: row(6), exponent: program.value,
            knee: parameters.knee, headroom: parameters.headroom, levels: parameters.levels,
            curveSize: UInt32(images.curve.size), cubeSize: UInt32(images.cube.size),
            rampSize: UInt32(images.ramp.size), encoding: program.encoding.rawValue)
        tables = try [images.curve, images.cube, images.ramp].map {
            $0.size > 0 ? try Self.upload($0, on: unused.device) : unused
        }
    }

    static func upload(
        _ table: FinalPassParameters.Table, on device: any MTLDevice
    ) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: table.width, height: table.height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw CompositionError.allocation
        }
        // A table always holds at least one tightly packed RGBA16F texel.
        table.halves.withUnsafeBytes {
            unsafe texture.replace(
                region: MTLRegionMake2D(0, 0, table.width, table.height), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: table.width * 8)
        }
        return texture
    }
}

extension CompositionShaders {
    static let conversion = """
        struct Conversion {
            float4 red, green, blue;
            float exponent, knee, headroom, levels;
            uint curveSize, cubeSize, rampSize, encoding;
        };
        float3 lookup(texture2d<float> table, uint size, float3 x) {
            float3 at = saturate(x) * float(size - 1) + 0.5f;
            return float3(table.sample(linearFilter, float2(at.r, 0.5f)).r,
                          table.sample(linearFilter, float2(at.g, 0.5f)).g,
                          table.sample(linearFilter, float2(at.b, 0.5f)).b);
        }
        float3 corner(texture2d<float> cube, uint size, uint3 i) {
            return cube.read(uint2(i.r + i.b * size, i.g)).rgb;
        }
        // Sort the three fractional coordinates to choose a tetrahedron.
        float3 tetrahedral(texture2d<float> cube, uint size, float3 x) {
            float3 p = saturate(x) * float(size - 1);
            uint3 i = min(uint3(p), uint3(size - 2));
            float3 f = p - float3(i);
            uint a = f.x > f.y ? 0 : 1, b = 1 - a, c = 2;
            if (f[c] > f[a]) { c = b; b = a; a = 2; }
            else if (f[c] > f[b]) { c = b; b = 2; }
            uint3 j = i, k = i + 1;
            j[a] += 1;
            k[c] -= 1;
            return corner(cube, size, i) * (1 - f[a])
                 + corner(cube, size, j) * (f[a] - f[b])
                 + corner(cube, size, k) * (f[b] - f[c])
                 + corner(cube, size, i + 1) * f[c];
        }

        fragment float4 convertFragment(Vertex v [[stage_in]],
                                        constant Conversion& t [[buffer(0)]],
                                        const device Quad* data [[buffer(1)]],
                                        texture2d<float> src [[texture(0)]],
                                        texture2d<float> curve [[texture(1)]],
                                        texture2d<float> cube [[texture(2)]],
                                        texture2d<float> ramp [[texture(3)]],
                                        texture2d<float> noise [[texture(4)]]) {
            const device Quad& q = data[v.record];
            float4 texels = q.texels;
            float2 at = clamp(mapped(q, v.position.xy), texels.xy, texels.zw);
            float3 s = src.read(uint2(at)).rgb;
            float3 light = select(s / 12.92f, sign(s) * pow((abs(s)+0.055f)/1.055f, 2.4f),
                                  abs(s) > 0.04045f);
            float3 color = max(float3(dot(t.red.xyz, light), dot(t.green.xyz, light),
                                      dot(t.blue.xyz, light)), 0.f);
            float peak = max(color.r, max(color.g, color.b));
            if (peak > t.knee) {
                float span = t.headroom - t.knee;
                float y = span > 0 ? t.knee + span * (1 - exp(-(peak-t.knee)/span)) : t.headroom;
                color *= y / peak;
            }
            float3 encoded;
            switch (t.encoding) {
                case 1: encoded = pow(color, 1.f / t.exponent); break;
                case 2: {
                    float3 p = pow(color * t.exponent, 0.1593017578125f);
                    encoded = pow((0.8359375f + 18.8515625f*p)/(1 + 18.6875f*p), 78.84375f);
                    break;
                }
                case 3: {
                    float3 x = color * t.exponent;
                    encoded = select(sqrt(3*x),
                        0.17883277f * log(max(12*x - 0.28466892f, 1e-8f)) + 0.55991073f,
                        x > 1.f / 12);
                    break;
                }
                case 4: encoded = lookup(curve, t.curveSize, color); break;
                default:
                    encoded = select(color * 12.92f, 1.055f * pow(color, 1.f/2.4f) - 0.055f,
                                     color > 0.0031308f);
                    if (t.encoding == 5) encoded = tetrahedral(cube, t.cubeSize, encoded);
            }
            if (t.rampSize) encoded = lookup(ramp, t.rampSize, encoded);
            uint2 p = uint2(v.position.xy);
            uint side = noise.get_width() - 1;
            float3 d(noise.read(p & side).r, noise.read((p + uint2(21,37)) & side).r,
                     noise.read((p + uint2(43,11)) & side).r);
            return float4(encoded + (d - 0.5f)/t.levels, 1);
        }
        """
}
