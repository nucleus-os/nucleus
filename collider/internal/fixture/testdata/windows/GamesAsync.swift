import NucleusInput

@main
struct GamesAsync {
    static func main() async {
        let key = await Task.detached { PhysicalKey(rawValue: 100) }.value
        precondition(key == .letterA)
    }
}
