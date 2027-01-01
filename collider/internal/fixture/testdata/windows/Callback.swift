import CallbackProbe
import CxxStdlib

private final class Capture {
    let increment: Int32 = 5
}

@main
struct CallbackTest {
    static func main() {
        weak var witness: Capture?
        do {
            let capture = Capture()
            witness = capture
            installCallback(.init { $0 + capture.increment })
        }
        precondition(witness != nil)
        let message = String(repeating: "Bitmeadow", count: 16)
        let result = invokeCallback(std.string(message))
        precondition(String(result) == message + "42")
        clearCallback()
        precondition(witness == nil)
        print("MSVC callback ok")
    }
}
