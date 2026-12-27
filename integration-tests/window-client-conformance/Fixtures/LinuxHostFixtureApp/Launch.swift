import Foundation
import LinuxHost
import Nucleus
import PaintingVulkan
import WindowClientRender

/// The application as any is launched. With `NUCLEUS_FIXTURE_RENDERER=native`
/// set the native renderer draws its windows, which it says once for each
/// device it draws them on.
@main
enum Launch {
    @MainActor static func main() {
        guard ProcessInfo.processInfo.environment["NUCLEUS_FIXTURE_RENDERER"] == "native" else {
            return LinuxHostFixtureApp.main()
        }
        LinuxApplicationAssembly.run(
            LinuxHostFixtureApp.self,
            composer: WindowComposer { gpu, driver in
                FileHandle.standardOutput.write(Data("native renderer\n".utf8))
                return VulkanFrameComposer(gpu, driver)
            })
    }
}
