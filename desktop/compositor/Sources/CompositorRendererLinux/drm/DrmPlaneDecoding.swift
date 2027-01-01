internal import DmaBufLayout
import Glibc
internal import BitmeadowGraphics

/// How a plane turns a YCbCr buffer into the R'G'B' its color pipeline takes.
/// Either way the plane places chroma itself, whatever its client declares.
enum DrmPlaneDecoding: Sendable, Equatable {
    /// By its `COLOR_ENCODING` and `COLOR_RANGE`.
    case properties(DrmDecodingProperties)
    /// By the matrix its color pipelines start with. NVIDIA's planes ignore
    /// both properties for a client that enables color pipelines.
    case pipeline
}

/// What a YCbCr buffer's codes stand for.
struct DrmVideo: Sendable, Equatable {
    var encoding: YCbCrEncoding
    var bits: Int

    /// Nil for a format that is not YCbCr.
    init?(format: UInt32, encoding: YCbCrEncoding) {
        guard DrmFourcc.isYCbCr(format) else { return nil }
        self.encoding = encoding
        bits = format == DrmFourcc.p010 ? 10 : 8
    }

    /// The row-major 3×4 matrix that decodes what NVIDIA's planes read: Cr, Y'
    /// and Cb in the channels of R, G and B, each a code over the number of
    /// codes rather than over the largest (nvkms-evo3.c, `FMTMatrix`).
    var nvidiaMatrix: [Double] {
        let codes = exp2(Double(bits))
        let step = codes / 256
        let (black, luma, chroma): (Double, Double, Double) =
            switch encoding.range {
            case .full: (0, codes - 1, codes - 1)
            case .limited: (16 * step, 219 * step, 224 * step)
            }
        let (red, blue): (Double, Double) =
            switch encoding.matrix {
            case .bt601: (0.299, 0.114)
            case .bt709: (0.2126, 0.0722)
            case .bt2020: (0.2627, 0.0593)
            }
        let green = 1 - red - blue
        // What Cr and Cb, each -0.5...0.5, add to each of R', G' and B'.
        let fromChroma: [(cr: Double, cb: Double)] = [
            (cr: 2 * (1 - red), cb: 0),
            (cr: -2 * (1 - red) * red / green, cb: -2 * (1 - blue) * blue / green),
            (cr: 0, cb: 2 * (1 - blue)),
        ]
        let lumaScale = codes / luma
        let chromaScale = codes / chroma
        let neutral = 128 * step / chroma
        var rows: [Double] = []
        for weight in fromChroma {
            let offset = -black / luma - (weight.cr + weight.cb) * neutral
            rows += [weight.cr * chromaScale, lumaScale, weight.cb * chromaScale, offset]
        }
        return rows
    }
}

/// A plane's `COLOR_ENCODING` and `COLOR_RANGE`, with the value of each
/// choice it offers.
struct DrmDecodingProperties: Sendable, Equatable {
    /// What one commit sets them to.
    struct Setting: Sendable, Hashable {
        var encodingProperty: UInt32
        var encoding: UInt64
        var rangeProperty: UInt32
        var range: UInt64
    }

    private let encodingProperty: UInt32
    private let encodings: [YCbCrEncoding.Matrix: UInt64]
    private let rangeProperty: UInt32
    private let ranges: [YCbCrEncoding.Range: UInt64]

    /// Nil where the plane lacks either.
    init?(plane: [DrmPropertyEntry]) {
        guard let encoding = plane.first(where: { $0.name == "COLOR_ENCODING" }),
            let range = plane.first(where: { $0.name == "COLOR_RANGE" })
        else { return nil }
        encodingProperty = encoding.id
        encodings = [
            .bt601: "ITU-R BT.601 YCbCr", .bt709: "ITU-R BT.709 YCbCr",
            .bt2020: "ITU-R BT.2020 YCbCr",
        ].compactMapValues { encoding.enumValue(named: $0) }
        rangeProperty = range.id
        ranges = [.limited: "YCbCr limited range", .full: "YCbCr full range"]
            .compactMapValues { range.enumValue(named: $0) }
    }

    /// Nil where the plane does not offer `encoding`.
    func setting(for encoding: YCbCrEncoding) -> Setting? {
        guard let matrix = encodings[encoding.matrix], let range = ranges[encoding.range]
        else { return nil }
        return Setting(
            encodingProperty: encodingProperty, encoding: matrix, rangeProperty: rangeProperty,
            range: range)
    }
}

extension DrmPlaneColorPipelines {
    /// Whether an integer buffer's chain starts with a matrix it can do
    /// without.
    var startsWithMatrix: Bool {
        pipelines.contains { !$0.isForFloat && $0.firstMatrix != nil }
    }
}

extension DrmColorPipeline {
    /// The matrix the chain starts with, if it can be bypassed.
    fileprivate var firstMatrix: (colorop: UInt32, property: UInt32)? {
        guard let first = colorops.first, first.isBypassable, case .matrix(let data) = first.kind
        else { return nil }
        return (first.id, data)
    }
}

extension DrmPlaneColorSolution {
    /// The program that shows a buffer of `video` where `solution` shows an
    /// R'G'B' buffer in its colors, nil showing that one as it is. Nil where
    /// the plane cannot decode it.
    static func decoding(
        _ video: DrmVideo, by decoding: DrmPlaneDecoding, then solution: DrmPlaneColorSolution?,
        on planes: DrmPlaneColorPipelines?
    ) -> DrmPlaneColorSolution? {
        var result = solution ?? DrmPlaneColorSolution(pipeline: nil, settings: [])
        result.showsSignal = false
        switch decoding {
        case .properties(let properties):
            guard let setting = properties.setting(for: video.encoding) else { return nil }
            result.decoding = setting
        case .pipeline:
            guard
                let first = planes?.pipelines.first(where: { $0.value == result.pipeline })?
                    .firstMatrix,
                let index = result.settings.firstIndex(where: { $0.colorop == first.colorop }),
                result.settings[index].program == nil
            else { return nil }
            result.settings[index].program = .matrix(
                property: first.property, values: video.nvidiaMatrix)
        }
        return result
    }
}
