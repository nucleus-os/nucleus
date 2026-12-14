import NucleusDiagnostics

final class Lifetime: Sendable {
    deinit { print("released") }
}

let logger = NucleusLogger(subsystem: "test")
let prefix = "[nucleus][info][test] "
var lifetime: Lifetime? = Lifetime()
weak var observed = lifetime
let limit = prefix.utf8.count + 4
let first = NucleusLogging.install(maximumRecordBytes: limit) { [owner = lifetime!] line in
    precondition(line == "[nucleus][info][test] é\n")
    print(line, terminator: "")
    let nested = NucleusLogging.install(maximumRecordBytes: 1) { truncated in
        precondition(truncated == "\n")
        print("nested")
    }
    NucleusLogger(subsystem: "nested").warning("inside")
    nested.cancel()
    withExtendedLifetime(owner) { print("returning") }
}
lifetime = nil
precondition(observed != nil)
logger.info("é🙂")
precondition(observed == nil)
let last = NucleusLogging.install(maximumRecordBytes: 64) { line in
    precondition(line == "[nucleus][error][test] final\n")
    print(line, terminator: "")
}
first.cancel()
logger.error("final")
last.cancel()
last.cancel()
#if arch(wasm32)
logger.debug("no receiver")
#endif
