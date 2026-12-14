// nucleus-gpu-performance: holds a floor under a GPU's clocks while a
// compositor holds a lease on it. It runs as root, started by systemd on
// its socket, and stays resident once started, with NVML initialized, so a
// lease taken at the first key of a chord raises the clocks before the key
// that starts the motion.
//
// `--reset` clears every floor the service recorded holding, which its unit
// runs after the service stops for any reason, so no floor outlives it.

import Foundation
import Glibc
import NucleusGPUPerformance
import NucleusGPUPerformanceC

/// Where the service records the floors it holds, for `--reset`.
let floorsPath = "/run/nucleus-gpu-performance/floored"

func log(_ message: String) {
    // journald reads stderr; the priority prefix marks the line notice.
    FileHandle.standardError.write(Data("<5>\(message)\n".utf8))
}

/// The floors recorded as held.
func recordedFloors() -> [String] {
    guard let text = try? String(contentsOfFile: floorsPath, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").map(String.init)
}

/// Record `busIDs` as the floors held, replacing the file atomically.
func record(_ busIDs: [String]) {
    let text = busIDs.map { $0 + "\n" }.joined()
    try? text.write(toFile: floorsPath, atomically: true, encoding: .utf8)
}

let system = SystemLeases(log: log)

if CommandLine.arguments.dropFirst() == ["--reset"] {
    for busID in recordedFloors() { system.clearFloor(busID: busID) }
    record([])
    exit(0)
}
guard CommandLine.arguments.count == 1 else {
    log("usage: nucleus-gpu-performance [--reset]")
    exit(64)
}
guard sd_listen_fds(1) == 1 else {
    log("nucleus-gpu-performance runs from its socket unit")
    exit(64)
}
let listener = SD_LISTEN_FDS_START

// A floor recorded by a run that ended without its unit's reset.
for busID in recordedFloors() { system.clearFloor(busID: busID) }
record([])

var signals = sigset_t()
unsafe sigemptyset(&signals)
unsafe sigaddset(&signals, SIGTERM)
unsafe sigaddset(&signals, SIGINT)
unsafe sigprocmask(SIG_BLOCK, &signals, nil)
let stop = unsafe signalfd(-1, &signals, Int32(SFD_CLOEXEC | SFD_NONBLOCK))

let server = LeaseServer(listener: listener, system: system)
var recorded: [String] = []
while true {
    let running = server.step(timeoutMilliseconds: -1, stop: stop)
    if server.flooredBusIDs != recorded {
        recorded = server.flooredBusIDs
        record(recorded)
    }
    guard running else { break }
}
server.releaseAll()
record([])
