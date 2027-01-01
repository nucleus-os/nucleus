import BitmeadowFoundation

/// Construct geometry without any application or graphics import.
public func makeFoundationValues() -> Rect {
    Rect(origin: Point(x: 2, y: 3), size: Size(width: 40, height: 20))
}

/// Run the same headless consumer on both native roles and standalone Wasm.
public func exerciseFoundation() {
    let middle = makeFoundationValues().insetBy(dx: 4, dy: 5)
    precondition(middle == Rect(x: 6, y: 8, width: 32, height: 10))
    let registration = BitmeadowLogging.install(maximumRecordBytes: 64) { line in
        precondition(line == "[bitmeadow][info][headless] ready\n")
        print(line, terminator: "")
    }
    BitmeadowLogger(subsystem: "headless").info("ready")
    registration.cancel()
}
