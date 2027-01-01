import Glibc
internal import CompositorLcmsC
package import BitmeadowGraphics

/// Why an ICC profile cannot characterize a display.
package struct ColorProfileError: Error, Equatable, CustomStringConvertible {
    /// The profile's file, or empty for a profile given as bytes.
    package var path: String
    package var reason: String

    package init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }

    package var description: String {
        path.isEmpty ? "ICC profile: \(reason)" : "ICC profile \(path): \(reason)"
    }
}

/// Characterizes displays from ICC profiles, through Little CMS.
package enum ColorProfile {
    /// The edge of the cube a LUT profile is sampled on.
    package static let lutSize = 33
    /// The points each sampled tone response curve has.
    package static let toneCurvePoints = 1024

    /// The display the profile at `path` characterizes.
    package static func characterize(contentsOf path: String) throws(ColorProfileError)
        -> ColorProfileCharacterization
    {
        let bytes = try read(path)
        do throws(ColorProfileError) {
            return try characterize(bytes)
        } catch {
            throw ColorProfileError(path: path, reason: error.reason)
        }
    }

    /// The display the profile in `bytes` characterizes: an RGB display
    /// profile, matrix-shaper or LUT-based.
    package static func characterize(_ bytes: [UInt8]) throws(ColorProfileError)
        -> ColorProfileCharacterization
    {
        func fail(_ reason: String) -> ColorProfileError {
            ColorProfileError(path: "", reason: reason)
        }
        guard
            let profile = bytes.withUnsafeBytes({ buffer in
                unsafe cmsOpenProfileFromMem(buffer.baseAddress, cmsUInt32Number(buffer.count))
            })
        else { throw fail("not an ICC profile (\(bytes.count) bytes)") }
        defer { unsafe _ = cmsCloseProfile(profile) }
        guard unsafe cmsGetDeviceClass(profile) == cmsSigDisplayClass else {
            throw fail("not a display profile")
        }
        guard unsafe cmsGetColorSpace(profile) == cmsSigRgbData else {
            throw fail("not an RGB profile")
        }
        guard let colorants = unsafe pcsColorants(profile) else {
            throw fail("its colorants do not convert to XYZ")
        }
        let adaptation = unsafe chromaticAdaptation(profile)
        let native = adaptation.inverse
        func chromaticity(_ xyz: SIMD3<Double>) -> Chromaticity {
            let adapted = native.applied(to: xyz)
            let sum = adapted.sum()
            return Chromaticity(x: adapted.x / sum, y: adapted.y / sum)
        }
        let primaries = DisplayPrimaries(
            red: chromaticity(colorants.red), green: chromaticity(colorants.green),
            blue: chromaticity(colorants.blue), white: chromaticity(colorants.white))
        var whiteLuminance: Double?
        if let luminance = unsafe cmsReadTag(profile, cmsSigLuminanceTag) {
            let y = unsafe luminance.assumingMemoryBound(to: cmsCIEXYZ.self).pointee.Y
            whiteLuminance = y > 0 ? y : nil
        }

        if unsafe cmsIsMatrixShaper(profile) != 0 {
            guard let transfer = unsafe matrixTransfer(profile) else {
                throw fail("its tone response curves do not invert")
            }
            return ColorProfileCharacterization(
                primaries: primaries, transfer: transfer, whiteLuminance: whiteLuminance,
                profile: bytes)
        }
        guard let lut = unsafe sampledLUT(profile) else {
            throw fail("its conversion from sRGB does not build")
        }
        // A LUT profile's conversion replaces the transfer function; its
        // neutral axis's exponent summarizes it.
        return ColorProfileCharacterization(
            primaries: primaries, transfer: .gamma(colorants.grayExponent),
            whiteLuminance: whiteLuminance, lut: lut, profile: bytes)
    }

    // MARK: Colorants

    private struct Colorants {
        var red, green, blue, white: SIMD3<Double>
        /// The exponent of the display's response at mid gray.
        var grayExponent: Double
    }

    /// The profile's primaries, white, and mid gray in its D50 connection
    /// space.
    private static func pcsColorants(_ profile: cmsHPROFILE) -> Colorants? {
        guard let xyz = unsafe cmsCreateXYZProfile() else { return nil }
        defer { unsafe _ = cmsCloseProfile(xyz) }
        guard
            let transform = unsafe cmsCreateTransform(
                profile, bitmeadow_lcms_rgb_double, xyz, bitmeadow_lcms_xyz_double,
                cmsUInt32Number(INTENT_RELATIVE_COLORIMETRIC), 0)
        else { return nil }
        defer { unsafe cmsDeleteTransform(transform) }
        func convert(_ r: Double, _ g: Double, _ b: Double) -> SIMD3<Double> {
            var input = [r, g, b]
            var output = [0.0, 0.0, 0.0]
            unsafe cmsDoTransform(transform, &input, &output, 1)
            return SIMD3(output[0], output[1], output[2])
        }
        let white = convert(1, 1, 1)
        let gray = convert(0.5, 0.5, 0.5)
        let exponent =
            white.y > 0 && gray.y > 0 && gray.y < white.y
            ? log(gray.y / white.y) / log(0.5) : 2.2
        return Colorants(
            red: convert(1, 0, 0), green: convert(0, 1, 0), blue: convert(0, 0, 1),
            white: white, grayExponent: exponent)
    }

    /// The adaptation that took the display's colorants into the D50
    /// connection space: the profile's `chad` matrix, else Bradford from a
    /// version 2 profile's media white, else none.
    private static func chromaticAdaptation(_ profile: cmsHPROFILE) -> Matrix3 {
        if let raw = unsafe cmsReadTag(profile, cmsSigChromaticAdaptationTag) {
            // The tag is a 3×3 matrix of doubles, by row.
            let m = unsafe raw.assumingMemoryBound(to: Double.self)
            return unsafe Matrix3(
                columns: (
                    SIMD3(m[0], m[3], m[6]), SIMD3(m[1], m[4], m[7]), SIMD3(m[2], m[5], m[8])
                ))
        }
        if let raw = unsafe cmsReadTag(profile, cmsSigMediaWhitePointTag) {
            let white = unsafe raw.assumingMemoryBound(to: cmsCIEXYZ.self).pointee
            let source = SIMD3(white.X, white.Y, white.Z)
            if ((source - d50) * (source - d50)).sum() > 1e-6 {
                return Matrix3.bradford(from: source, to: d50)
            }
        }
        return .identity
    }

    private static let d50 = SIMD3(0.9642, 1.0, 0.8249)

    // MARK: Matrix-shaper transfer

    /// A matrix-shaper profile's encoding: sRGB or a pure power law when its
    /// curves are one, else each channel's measured curve, inverted to map
    /// linear light to the value sent.
    private static func matrixTransfer(_ profile: cmsHPROFILE) -> OutputTransferFunction? {
        var curves: [OpaquePointer] = unsafe []
        for tag in [cmsSigRedTRCTag, cmsSigGreenTRCTag, cmsSigBlueTRCTag] {
            guard let raw = unsafe cmsReadTag(profile, tag) else { return nil }
            unsafe curves.append(OpaquePointer(raw))
        }
        let srgbTolerance: Float = 0.5 / 255
        let isSRGB = unsafe curves.allSatisfy { curve in
            (0...255).allSatisfy { step in
                let encoded = Float(step) / 255
                let decoded = unsafe cmsEvalToneCurveFloat(curve, encoded)
                return (decoded - Float(srgbDecode(Double(encoded)))).magnitude <= srgbTolerance
            }
        }
        if isSRGB { return .sRGB }
        let exponents = unsafe curves.map { curve -> Double? in
            guard unsafe cmsGetToneCurveParametricType(curve) == 1,
                let parameters = unsafe cmsGetToneCurveParams(curve)
            else { return nil }
            return unsafe parameters[0]
        }
        if let first = exponents[0], exponents.allSatisfy({ $0 == first }) {
            return .gamma(first)
        }
        var sampled: [[Float]] = []
        for unsafe curve in unsafe curves {
            guard let reversed = unsafe cmsReverseToneCurve(curve) else { return nil }
            defer { unsafe cmsFreeToneCurve(reversed) }
            sampled.append(
                (0..<toneCurvePoints).map { index in
                    unsafe cmsEvalToneCurveFloat(
                        reversed, Float(index) / Float(toneCurvePoints - 1))
                })
        }
        return .toneCurves(red: sampled[0], green: sampled[1], blue: sampled[2])
    }

    private static func srgbDecode(_ encoded: Double) -> Double {
        encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
    }

    // MARK: LUT profiles

    /// The conversion from sRGB-encoded values to the display's, sampled on
    /// the cube.
    private static func sampledLUT(_ profile: cmsHPROFILE) -> OutputColorLUT? {
        guard let srgb = unsafe cmsCreate_sRGBProfile() else { return nil }
        defer { unsafe _ = cmsCloseProfile(srgb) }
        guard
            let transform = unsafe cmsCreateTransform(
                srgb, bitmeadow_lcms_rgb_float, profile, bitmeadow_lcms_rgb_float,
                cmsUInt32Number(INTENT_RELATIVE_COLORIMETRIC), 0)
        else { return nil }
        defer { unsafe cmsDeleteTransform(transform) }
        let size = lutSize
        var input: [Float] = []
        input.reserveCapacity(size * size * size * 3)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let scale = Float(size - 1)
                    input += [Float(r) / scale, Float(g) / scale, Float(b) / scale]
                }
            }
        }
        var output = [Float](repeating: 0, count: input.count)
        unsafe cmsDoTransform(
            transform, &input, &output, cmsUInt32Number(size * size * size))
        return OutputColorLUT(size: size, values: output)
    }

    // MARK: Files

    private static func describeErrno() -> String {
        guard let message = unsafe strerror(errno) else { return "error \(errno)" }
        return unsafe String(cString: message)
    }

    private static func read(_ path: String) throws(ColorProfileError) -> [UInt8] {
        let descriptor = unsafe open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw ColorProfileError(path: path, reason: "cannot be opened: \(describeErrno())")
        }
        defer { close(descriptor) }
        var bytes: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = chunk.withUnsafeMutableBytes { buffer in
                unsafe Glibc.read(descriptor, buffer.baseAddress, buffer.count)
            }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else {
                throw ColorProfileError(path: path, reason: "cannot be read: \(describeErrno())")
            }
            if count == 0 { break }
            bytes += chunk[..<count]
            // An ICC profile is at most a few megabytes.
            guard bytes.count <= 64 << 20 else {
                throw ColorProfileError(path: path, reason: "is larger than 64 MiB")
            }
        }
        return bytes
    }
}

/// A 3×3 matrix of doubles, stored by column.
private struct Matrix3 {
    var columns: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)

    static let identity = Matrix3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)))

    /// The Bradford cone-response matrix.
    private static let bradfordCone = Matrix3(
        columns: (
            SIMD3(0.8951, -0.7502, 0.0389), SIMD3(0.2664, 1.7135, -0.0685),
            SIMD3(-0.1614, 0.0367, 1.0296)
        ))

    /// The Bradford adaptation from white `source` to white `destination`.
    static func bradford(from source: SIMD3<Double>, to destination: SIMD3<Double>) -> Matrix3 {
        let cone = bradfordCone
        let scale = cone.applied(to: destination) / cone.applied(to: source)
        let diagonal = Matrix3(
            columns: (SIMD3(scale.x, 0, 0), SIMD3(0, scale.y, 0), SIMD3(0, 0, scale.z)))
        return cone.inverse * diagonal * cone
    }

    func applied(to vector: SIMD3<Double>) -> SIMD3<Double> {
        columns.0 * vector.x + columns.1 * vector.y + columns.2 * vector.z
    }

    static func * (lhs: Matrix3, rhs: Matrix3) -> Matrix3 {
        Matrix3(
            columns: (
                lhs.applied(to: rhs.columns.0), lhs.applied(to: rhs.columns.1),
                lhs.applied(to: rhs.columns.2)
            ))
    }

    var inverse: Matrix3 {
        let (a, b, c) = columns
        let rows = (cross(b, c), cross(c, a), cross(a, b))
        let determinant = (a * rows.0).sum()
        let r0 = rows.0 / determinant
        let r1 = rows.1 / determinant
        let r2 = rows.2 / determinant
        return Matrix3(
            columns: (SIMD3(r0.x, r1.x, r2.x), SIMD3(r0.y, r1.y, r2.y), SIMD3(r0.z, r1.z, r2.z)))
    }

    private func cross(_ u: SIMD3<Double>, _ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
    }
}
