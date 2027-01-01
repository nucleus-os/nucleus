import Foundation  // FileHandle.standardError reports benchmark failures.
import BenchmarkSupport

@main
struct BitmeadowHeadlessBenchmarks {
    @MainActor
    static func main() async {
        do {
            #if PUBLICATION_PHASES
            let workloads = arrangedPublicationBenchmarks()
            #else
            let workloads =
                publicationBenchmarks()
                + textAndCollectionBenchmarks()
                + resourceBenchmarks()
                + renderModelBenchmarks()
                + pixelConversionBenchmarks()
            #endif
            try await BenchmarkProgram.run(
                workloads: workloads,
                arguments: Array(CommandLine.arguments.dropFirst()),
                productName: "BitmeadowHeadlessBenchmarks")
        } catch {
            FileHandle.standardError.write(Data("benchmark error: \(error)\n".utf8))
            exit(1)
        }
    }

}
