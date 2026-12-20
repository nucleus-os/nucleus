// An ordinary Windows application that the Windows host gate starts under
// Proton. It reports what it observes of itself on standard output.

import Nucleus
import WinSDK

@main
struct WindowsHostFixtureApp {
    static func main() {
        let size = Size(width: 640, height: 480)
        print("window \(Int(size.width))x\(Int(size.height)) process \(GetCurrentProcessId())")
    }
}
