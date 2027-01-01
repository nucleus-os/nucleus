import BitmeadowDiagnostics

final class Lifetime: Sendable {
    deinit { print("released") }
}

let logger = BitmeadowLogger(subsystem: "test")
let prefix = "[bitmeadow][info][test] "
var lifetime: Lifetime? = Lifetime()
weak var observed = lifetime
let limit = prefix.utf8.count + 4
let first = BitmeadowLogging.install(maximumRecordBytes: limit) { [owner = lifetime!] line in
    precondition(line == "[bitmeadow][info][test] é\n")
    print(line, terminator: "")
    let nested = BitmeadowLogging.install(maximumRecordBytes: 1) { truncated in
        precondition(truncated == "\n")
        print("nested")
    }
    BitmeadowLogger(subsystem: "nested").warning("inside")
    nested.cancel()
    withExtendedLifetime(owner) { print("returning") }
}
lifetime = nil
precondition(observed != nil)
logger.info("é🙂")
precondition(observed == nil)
let last = BitmeadowLogging.install(maximumRecordBytes: 64) { line in
    precondition(line == "[bitmeadow][error][test] final\n")
    print(line, terminator: "")
}
first.cancel()
logger.error("final")
last.cancel()
last.cancel()
#if arch(wasm32)
logger.debug("no receiver")
#endif
