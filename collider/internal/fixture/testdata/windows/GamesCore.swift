import NucleusInput

@main
struct GamesCore {
    static func main() {
        precondition(PhysicalKey(rawValue: 100) == .letterA)
    }
}
