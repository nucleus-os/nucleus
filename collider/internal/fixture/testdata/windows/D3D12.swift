import D3D12Probe

@main
struct D3D12Check {
    static func main() {
        let status = graphics.verifyTriangle(37, 113, 201)
        precondition(status == 0, "GPU check failed at stage \(status)")
        print("Swift D3D12 readback ok")
    }
}
