import NucleusTextBackend
import NucleusUITestSupport

@MainActor
func installTestTextBackend() {
    SkiaTextLayoutBackend.installIfNeeded(in: testTextSystem())
}
