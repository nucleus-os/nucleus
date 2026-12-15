import TextBackend
import UITestSupport

@MainActor
func installTestTextBackend() {
    SkiaTextLayoutBackend.installIfNeeded(in: testTextSystem())
}
