// Emits every kind of EngineProfile event for a few seconds: nested CPU zones, a plot, frame marks
// and GPU zones from synthetic timestamps. Build with -Xcc -DTRACY_ENABLE and record it with
// tracy-capture to check the client end to end (engine core plan, Phase 1).
// Usage: profile-smoke [seconds]

import EngineProfile
import Foundation

let seconds = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 3 : 3
print("EngineProfile: Tracy \(Profile.isEnabled ? "enabled" : "disabled"), running \(seconds) s")
Profile.setThreadName("smoke main")

var gpu = GPUProfiler()
let start = Date()
var frame: UInt64 = 0
while Date().timeIntervalSince(start) < seconds {
    Profile.zone("frame") {
        Profile.zone("simulate") { Thread.sleep(forTimeInterval: 0.004) }
        let record = Profile.Zone("record")
        Thread.sleep(forTimeInterval: 0.002)
        record.end()
    }
    Profile.plot("frame index", Double(frame))
    // A 1 GHz clock: 2 ms of culling, 5 ms of lighting.
    let base = frame * 16_000_000
    let timestamps = [
        GPUTimestamp(label: "start", ticks: base),
        GPUTimestamp(label: "cull", ticks: base + 2_000_000),
        GPUTimestamp(label: "lighting", ticks: base + 7_000_000),
    ]
    gpu.submit(name: "smoke GPU", timestamps: timestamps.span, frequency: 1e9, clockNow: 0)
    Profile.frameMark()
    frame += 1
    Thread.sleep(forTimeInterval: 0.008)
}
print("EngineProfile: \(frame) frames")
