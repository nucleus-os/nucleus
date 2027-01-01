import Glibc
import CompositorColorProfile
import CompositorLcmsC
import BitmeadowGraphics
import Testing

/// ICC display profiles as calibration tools write them, built with Little
/// CMS: matrix-shaper profiles with parametric or measured curves, and a
/// LUT-based profile sampled from a real conversion.
private enum ProfileFixture {
    static func xyY(_ c: Chromaticity) -> cmsCIExyY { cmsCIExyY(x: c.x, y: c.y, Y: 1) }

    /// A matrix-shaper display profile with `primaries` and one curve per
    /// channel.
    static func matrix(_ primaries: DisplayPrimaries, curve: OpaquePointer) -> cmsHPROFILE {
        var white = xyY(primaries.white)
        var triple = cmsCIExyYTRIPLE(
            Red: xyY(primaries.red), Green: xyY(primaries.green), Blue: xyY(primaries.blue))
        let curves: [OpaquePointer?] = unsafe [curve, curve, curve]
        return curves.withUnsafeBufferPointer { buffer in
            unsafe cmsCreateRGBProfile(&white, &triple, buffer.baseAddress)!
        }
    }

    static func gammaCurve(_ exponent: Double) -> OpaquePointer {
        unsafe cmsBuildGamma(nil, exponent)!
    }

    /// A measured curve that is no power law: the decoding mixes two
    /// exponents.
    static func measuredDecode(_ encoded: Double) -> Double {
        0.8 * pow(encoded, 2.4) + 0.2 * pow(encoded, 1.6)
    }

    static func measuredCurve() -> OpaquePointer {
        var values = (0..<4096).map { Float(measuredDecode(Double($0) / 4095)) }
        return unsafe cmsBuildTabulatedToneCurveFloat(nil, 4096, &values)!
    }

    static func bytes(_ profile: cmsHPROFILE) -> [UInt8] {
        var size: cmsUInt32Number = 0
        unsafe _ = cmsSaveProfileToMem(profile, nil, &size)
        var bytes = [UInt8](repeating: 0, count: Int(size))
        _ = bytes.withUnsafeMutableBytes { buffer in
            unsafe cmsSaveProfileToMem(profile, buffer.baseAddress, &size)
        }
        return bytes
    }

    /// A LUT-based display profile of a Display P3 panel with gamma 2.2: its
    /// AToB0 and BToA0 tags are 17³ cubes sampled from the matrix profile's
    /// conversions to and from Lab, and it has no colorant or curve tags.
    static func lut() -> [UInt8] {
        let curve = unsafe gammaCurve(2.2)
        defer { unsafe cmsFreeToneCurve(curve) }
        let panel = unsafe matrix(.displayP3, curve: curve)
        defer { unsafe _ = cmsCloseProfile(panel) }
        let lab = unsafe cmsCreateLab4Profile(nil)!
        defer { unsafe _ = cmsCloseProfile(lab) }
        let toLab = unsafe cmsCreateTransform(
            panel, bitmeadow_lcms_rgb_16, lab, bitmeadow_lcms_lab_16,
            cmsUInt32Number(INTENT_RELATIVE_COLORIMETRIC), 0)!
        defer { unsafe cmsDeleteTransform(toLab) }
        let fromLab = unsafe cmsCreateTransform(
            lab, bitmeadow_lcms_lab_16, panel, bitmeadow_lcms_rgb_16,
            cmsUInt32Number(INTENT_RELATIVE_COLORIMETRIC), 0)!
        defer { unsafe cmsDeleteTransform(fromLab) }

        let profile = unsafe cmsCreateProfilePlaceholder(nil)!
        defer { unsafe _ = cmsCloseProfile(profile) }
        unsafe cmsSetProfileVersion(profile, 4.3)
        unsafe cmsSetDeviceClass(profile, cmsSigDisplayClass)
        unsafe cmsSetColorSpace(profile, cmsSigRgbData)
        unsafe cmsSetPCS(profile, cmsSigLabData)
        unsafe _ = cmsWriteTag(profile, cmsSigMediaWhitePointTag, cmsD50_XYZ())
        unsafe _ = cmsWriteTag(
            profile, cmsSigChromaticAdaptationTag,
            cmsReadTag(panel, cmsSigChromaticAdaptationTag))

        // ICC stores cubes at 16 bits, between identity curves: each cube
        // holds the matrix profile's own conversion, in the v4 16-bit Lab
        // encoding both transforms use.
        let sampler: cmsSAMPLER16 = { input, output, cargo in
            unsafe cmsDoTransform(cargo, input, output, 1)
            return 1
        }
        for unsafe (tag, transform) in unsafe [(cmsSigAToB0Tag, toLab), (cmsSigBToA0Tag, fromLab)] {
            let pipeline = unsafe cmsPipelineAlloc(nil, 3, 3)!
            defer { unsafe cmsPipelineFree(pipeline) }
            let cube = unsafe cmsStageAllocCLut16bit(nil, 17, 3, 3, nil)!
            unsafe _ = cmsStageSampleCLut16bit(cube, sampler, transform, 0)
            unsafe _ = cmsPipelineInsertStage(
                pipeline, cmsAT_END, cmsStageAllocToneCurves(nil, 3, nil))
            unsafe _ = cmsPipelineInsertStage(pipeline, cmsAT_END, cube)
            unsafe _ = cmsPipelineInsertStage(
                pipeline, cmsAT_END, cmsStageAllocToneCurves(nil, 3, nil))
            unsafe _ = cmsWriteTag(profile, tag, UnsafeRawPointer(pipeline))
        }
        return unsafe bytes(profile)
    }
}

private func expectClose(
    _ actual: Chromaticity, _ expected: Chromaticity, within tolerance: Double = 1e-3,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    #expect(
        abs(actual.x - expected.x) < tolerance && abs(actual.y - expected.y) < tolerance,
        "\(actual) is not \(expected)", sourceLocation: sourceLocation)
}

private func expectPrimaries(
    _ actual: DisplayPrimaries, _ expected: DisplayPrimaries, within tolerance: Double = 1e-3,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    expectClose(actual.red, expected.red, within: tolerance, sourceLocation: sourceLocation)
    expectClose(actual.green, expected.green, within: tolerance, sourceLocation: sourceLocation)
    expectClose(actual.blue, expected.blue, within: tolerance, sourceLocation: sourceLocation)
    expectClose(actual.white, expected.white, within: tolerance, sourceLocation: sourceLocation)
}

@Suite struct ColorProfileTests {
    @Test func anSRGBProfileIsSRGB() throws {
        let profile = unsafe cmsCreate_sRGBProfile()!
        defer { unsafe _ = cmsCloseProfile(profile) }
        let characterization = try unsafe ColorProfile.characterize(ProfileFixture.bytes(profile))
        expectPrimaries(characterization.primaries, .sRGB)
        #expect(characterization.transfer == .sRGB)
        #expect(characterization.lut == nil)
    }

    @Test func aMatrixProfileRecoversItsNativePrimariesAndExponent() throws {
        let curve = unsafe ProfileFixture.gammaCurve(2.2)
        defer { unsafe cmsFreeToneCurve(curve) }
        let profile = unsafe ProfileFixture.matrix(.displayP3, curve: curve)
        defer { unsafe _ = cmsCloseProfile(profile) }
        let characterization = try unsafe ColorProfile.characterize(ProfileFixture.bytes(profile))
        // The profile stores D50-adapted colorants; the display's own D65
        // primaries come back.
        expectPrimaries(characterization.primaries, .displayP3)
        // ICC stores the exponent as s15Fixed16.
        guard case .gamma(let exponent) = characterization.transfer else {
            Issue.record("\(characterization.transfer) is not a power law")
            return
        }
        #expect(abs(exponent - 2.2) < 1.0 / 65536)
    }

    @Test func aMeasuredCurveBecomesItsInverse() throws {
        let curve = unsafe ProfileFixture.measuredCurve()
        defer { unsafe cmsFreeToneCurve(curve) }
        let profile = unsafe ProfileFixture.matrix(.sRGB, curve: curve)
        defer { unsafe _ = cmsCloseProfile(profile) }
        let characterization = try unsafe ColorProfile.characterize(ProfileFixture.bytes(profile))
        guard case .toneCurves(let red, let green, let blue) = characterization.transfer else {
            Issue.record("\(characterization.transfer) is not measured curves")
            return
        }
        #expect(red.count == ColorProfile.toneCurvePoints)
        #expect(red == green && green == blue)
        // Each point encodes its linear value: decoding it returns the value.
        for index in stride(from: 0, to: red.count, by: 97) {
            let linear = Double(index) / Double(red.count - 1)
            let decoded = ProfileFixture.measuredDecode(Double(red[index]))
            #expect(abs(decoded - linear) < 2e-3, "point \(index): \(decoded) for \(linear)")
        }
    }

    @Test func aLUTProfileBecomesACubeFromSRGBToTheDevice() throws {
        let characterization = try ColorProfile.characterize(ProfileFixture.lut())
        expectPrimaries(characterization.primaries, .displayP3, within: 3e-3)
        let lut = try #require(characterization.lut)
        #expect(lut.size == ColorProfile.lutSize)

        // The cube's corners hold what the panel's own conversion gives, in
        // linear light: the profile's 17-point cubes approximate the panel,
        // and near black a small difference in light is a large one in its
        // encoded values. They agree within 1% of white.
        let curve = unsafe ProfileFixture.gammaCurve(2.2)
        defer { unsafe cmsFreeToneCurve(curve) }
        let panel = unsafe ProfileFixture.matrix(.displayP3, curve: curve)
        defer { unsafe _ = cmsCloseProfile(panel) }
        let srgb = unsafe cmsCreate_sRGBProfile()!
        defer { unsafe _ = cmsCloseProfile(srgb) }
        let direct = unsafe cmsCreateTransform(
            srgb, bitmeadow_lcms_rgb_float, panel, bitmeadow_lcms_rgb_float,
            cmsUInt32Number(INTENT_RELATIVE_COLORIMETRIC), 0)!
        defer { unsafe cmsDeleteTransform(direct) }
        let last = lut.size - 1
        for (r, g, b) in [(last, 0, 0), (0, last, 0), (0, 0, last), (last, last, last), (0, 0, 0)] {
            var input: [Float] = [Float(r / last), Float(g / last), Float(b / last)]
            var expected: [Float] = [0, 0, 0]
            unsafe cmsDoTransform(direct, &input, &expected, 1)
            let actual = lut.value(r: r, g: g, b: b)
            for channel in 0..<3 {
                let light = pow(Double(actual[channel]), 2.2)
                let expectedLight = pow(Double(expected[channel]), 2.2)
                #expect(
                    abs(light - expectedLight) < 0.01,
                    "corner \(r),\(g),\(b) channel \(channel): \(actual) for \(expected)")
            }
        }
    }

    @Test func bytesThatAreNoProfileAreRefused() {
        #expect(throws: ColorProfileError(path: "", reason: "not an ICC profile (64 bytes)")) {
            try ColorProfile.characterize([UInt8](repeating: 0x5A, count: 64))
        }
    }

    @Test func aPrinterProfileIsRefused() {
        let profile = unsafe cmsCreate_sRGBProfile()!
        defer { unsafe _ = cmsCloseProfile(profile) }
        unsafe cmsSetDeviceClass(profile, cmsSigOutputClass)
        let bytes = unsafe ProfileFixture.bytes(profile)
        #expect(throws: ColorProfileError(path: "", reason: "not a display profile")) {
            try ColorProfile.characterize(bytes)
        }
    }

    @Test func aProfileFileIsReadAndAMissingOneIsNamed() throws {
        let profile = unsafe cmsCreate_sRGBProfile()!
        defer { unsafe _ = cmsCloseProfile(profile) }
        var template = Array("/tmp/bitmeadow-profile-XXXXXX".utf8CString)
        let descriptor = unsafe mkstemp(&template)
        try #require(descriptor >= 0)
        let path = String(
            decoding: template.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)
        defer { unsafe unlink(path) }
        let bytes = unsafe ProfileFixture.bytes(profile)
        _ = bytes.withUnsafeBytes { unsafe write(descriptor, $0.baseAddress, $0.count) }
        close(descriptor)
        #expect(try ColorProfile.characterize(contentsOf: path).transfer == .sRGB)

        let missing = path + ".missing"
        do {
            _ = try ColorProfile.characterize(contentsOf: missing)
            Issue.record("a missing profile characterized a display")
        } catch {
            #expect(error.path == missing)
            #expect(error.description.hasPrefix("ICC profile \(missing): cannot be opened"))
        }
    }
}
