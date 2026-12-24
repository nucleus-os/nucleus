// The display controller's transfer function on NVIDIA, after its planes blend.
//
// The kernel's `GAMMA_LUT` samples linear light evenly, too coarsely near black
// for a display's transfer function. The driver's own `NV_CRTC_REGAMMA_*`
// properties reach the hardware's logarithmic table instead: with the transfer
// function set to PQ, the driver samples the CRTC's linear light at the points
// below and looks each sample's PQ code up in a table the client supplies.
// That table can hold any function, so a plane decodes and applies its matrix,
// and the CRTC encodes for the display.

import Glibc

/// The CRTC properties an output curve is committed through.
struct NvidiaOutputCurveProperties: Sendable, Equatable {
    var transferFunction: UInt32
    var table: UInt32
    var divisor: UInt32
    var defaultFunction: UInt64
    var perceptualQuantizer: UInt64

    /// The properties of a CRTC that has them all, with the table size the
    /// curve is computed for; nil on any other driver.
    static func discover(crtc: [DrmPropertyEntry]) -> NvidiaOutputCurveProperties? {
        func entry(_ name: String) -> DrmPropertyEntry? { crtc.first { $0.name == name } }
        guard let function = entry("NV_CRTC_REGAMMA_TF"),
            let table = entry("NV_CRTC_REGAMMA_LUT"),
            let divisor = entry("NV_CRTC_REGAMMA_DIVISOR"),
            entry("NV_CRTC_REGAMMA_LUT_SIZE")?.value == UInt64(NvidiaOutputCurve.tableSize),
            let defaultFunction = function.enumValue(named: "Default"),
            let quantizer = function.enumValue(named: "PQ (Perceptual Quantizer)")
        else { return nil }
        return NvidiaOutputCurveProperties(
            transferFunction: function.id, table: table.id, divisor: divisor.id,
            defaultFunction: defaultFunction, perceptualQuantizer: quantizer)
    }

    /// Commit `curve` on `crtc` from the table in `blob`, or leave its signal
    /// as the planes blend it when nil.
    func add(
        _ curve: NvidiaOutputCurve?, blob: UInt32, crtc: UInt32,
        into builder: inout AtomicRequestBuilder
    ) {
        builder.add(
            objectId: crtc, propertyId: transferFunction,
            value: curve == nil ? defaultFunction : perceptualQuantizer,
            label: "crtc.NV_CRTC_REGAMMA_TF")
        builder.add(
            objectId: crtc, propertyId: table, value: curve == nil ? 0 : UInt64(blob),
            label: "crtc.NV_CRTC_REGAMMA_LUT")
        builder.add(
            objectId: crtc, propertyId: divisor,
            value: DrmColorBlob.s3132(curve?.divisor ?? 1),
            label: "crtc.NV_CRTC_REGAMMA_DIVISOR")
    }
}

/// One transfer function for each channel, as the table the driver takes.
struct NvidiaOutputCurve: Sendable, Hashable {
    static let tableSize = 1024
    /// The bits the display's link carries at most. The controller drops the
    /// others, so each entry is half a step above its result.
    private static let linkLevels = 1023.0

    /// The linear light at the end of the hardware's range: the first power
    /// of two past the display's peak, so white lies on a sample and the peak
    /// away from the end, where the driver interpolates past the last entry.
    let divisor: Double
    /// Interleaved RGB, U0.16.
    let entries: [UInt16]

    /// The linear light the hardware samples, over `0...1` of its range: each
    /// octave's samples lie evenly within it, more of them toward white.
    static let samples: [Double] = {
        let octaves = [
            0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 2, 2, 3, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
            4, 5, 5, 5,
        ]
        var samples: [Double] = []
        for (index, bits) in octaves.enumerated() {
            let low = index == 0 ? 0 : exp2(Double(index - octaves.count))
            let high = exp2(Double(index - octaves.count + 1))
            for step in 0..<(1 << bits) {
                samples.append(low + (high - low) * Double(step) / Double(1 << bits))
            }
        }
        return samples + [1]
    }()

    /// The driver's PQ code of each sample: fourteen bits, held in the top of
    /// sixteen.
    static let codes: [UInt16] = samples.map { sample in
        let encoded = DrmCurve.pq125InverseEOTF(sample * 125)
        return UInt16(min(Int((encoded * 16383).rounded()) * 4, 65535))
    }

    /// The entries the driver interpolates for a sample's code, and the
    /// distance between them in sixty-thirds.
    static func position(of code: UInt16) -> (entry: Int, fraction: Int) {
        let entry = Int(code >> 6)
        return (entry, entry + 1 < tableSize ? Int(code & 63) : 0)
    }

    /// The table that makes the controller compute `encode`, which takes a
    /// linear value in `0...peak` and a channel.
    init(peak: Double, _ encode: (Double, Int) -> Double) {
        let divisor = exp2(log2(peak).rounded(.down) + 1)
        self.divisor = divisor
        var entries = [UInt16?](repeating: nil, count: Self.tableSize * 3)
        for channel in 0..<3 {
            for (sample, code) in zip(Self.samples, Self.codes) {
                let value = min(max(encode(min(sample * divisor, peak), channel), 0), 1)
                let result = UInt16(min((value * Self.linkLevels + 0.5) * 64, 65535))
                let (entry, fraction) = Self.position(of: code)
                // Both entries hold the sample's own result, so it needs no
                // interpolation. Samples share entries near black, where the
                // first to take one is the darker.
                for index in fraction == 0 ? [entry] : [entry, entry + 1] {
                    let slot = index * 3 + channel
                    if entries[slot] == nil || sample > Self.sharedBelow { entries[slot] = result }
                }
            }
            // Entries no sample reads continue the curve.
            var last: UInt16 = 0
            for index in 0..<Self.tableSize {
                last = entries[index * 3 + channel] ?? last
                entries[index * 3 + channel] = last
            }
        }
        self.entries = entries.map { $0 ?? 0 }
    }

    /// Samples up to here crowd within a few entries of black.
    private static let sharedBelow = exp2(-21.0)

    /// The bytes of an array of `struct drm_color_lut`.
    var bytes: [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(entries.count / 3 * 8)
        for index in stride(from: 0, to: entries.count, by: 3) {
            for word in [entries[index], entries[index + 1], entries[index + 2], 0] {
                bytes += [UInt8(word & 0xFF), UInt8(word >> 8)]
            }
        }
        return bytes
    }

    /// The code the link carries, over its ten bits, for one channel's linear
    /// light: the driver's interpolation of the table and the hardware's
    /// between the samples. A physical display measured it.
    func link(_ linear: Double, channel: Int) -> Double {
        func sampled(_ index: Int) -> Double {
            let (entry, fraction) = Self.position(of: Self.codes[index])
            let low = Int(entries[entry * 3 + channel])
            guard fraction > 0 else { return Double(low) }
            let high = Int(entries[(entry + 1) * 3 + channel])
            return Double(low * (63 - fraction) / 63 + high * fraction / 63)
        }
        let input = min(max(linear, 0) / divisor, 1)
        let upper = Self.samples.firstIndex { $0 > input } ?? Self.samples.count - 1
        let low = Self.samples[upper - 1]
        let fraction = (input - low) / (Self.samples[upper] - low)
        let value = sampled(upper - 1) + (sampled(upper) - sampled(upper - 1)) * fraction
        return min((value / 64).rounded(.down), Self.linkLevels)
    }
}
