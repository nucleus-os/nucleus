import CRT
import BitmeadowInput

@main
struct AsyncControl {
    static func main() async {
        print("Async control started")
        fflush(nil)
        let key = await Task.detached {
            print("Worker running")
            fflush(nil)
            return PhysicalKey(rawValue: 100)
        }.value
        precondition(key == .letterA)
        print("Async control completed")
        fflush(nil)
    }
}
