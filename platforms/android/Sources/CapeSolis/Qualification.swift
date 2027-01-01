import Bitmeadow

@MainActor
package func observeGuide(_ root: View?, _ field: TextField?) -> (Int64, UInt64, Bool) {
    let guide = root as? CapeGuide
    let input: Int64 =
        switch field?.stringValue {
        case "trail": 1
        case "trailx": 2
        default: 0
        }
    return (input, guide?.skyCompletions ?? 0, guide?.transitioning == true)
}
