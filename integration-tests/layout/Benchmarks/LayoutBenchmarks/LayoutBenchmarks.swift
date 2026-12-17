import NucleusUI
import ViewBenchmarkSupport

@main
private struct LayoutBenchmarks: ViewStorage {
    static let direct = true
    func insert(_ view: View, parent: Int, measured: Bool) {}
    func move(_ action: Int) {}
    func update(_ index: Int, _ view: View, measured: Bool) {}
    func arrange(_ views: [View]) { views[0].layoutIfNeeded() }
    static func main() throws { try ViewRun.run(Self.self) }
}
