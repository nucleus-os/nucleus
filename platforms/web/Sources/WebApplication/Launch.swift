import BitmeadowApp
import BitmeadowUI
import TextBackend
import WebHost

@MainActor private(set) var application: WebAppHost?
@MainActor let externalImages = WebExternalImages()

@MainActor @c(installWebHost)
public func installWebHost() -> Bool {
    guard application == nil else { return false }
    do {
        application = try WebAppHost.install(externalImages: externalImages) {
            let text = TextSystem()
            precondition(SkiaTextLayoutBackend.install(in: text))
            return text
        }
        return true
    } catch {
        print("Browser host installation failed", error)
        return false
    }
}

@MainActor @c(webHostStarted)
public func webHostStarted() -> Bool { application?.started == true }

@MainActor @c(webEvent)
public func webEvent() { application?.receiveEvent() }

@MainActor
func detachApplication() {
    application?.detach()
    application = nil
}
