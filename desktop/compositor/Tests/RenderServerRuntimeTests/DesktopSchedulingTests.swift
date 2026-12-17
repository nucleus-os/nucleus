import Testing
@testable import RenderServerRuntime

@Suite struct DesktopSchedulingTests {
    @Test func serviceUsesBothAffinityAndAncestorQuotas() {
        let files = [
            "/proc/thread-self/status": "Name:\ttest\nCpus_allowed_list:\t0-3,6,9-16\n",
            "/proc/self/cgroup": "0::/session/renderer\n",
            "/sys/fs/cgroup/session/renderer/cpu.max": "max 100000\n",
            "/sys/fs/cgroup/session/cpu.max": "350000 100000\n",
        ]
        let budget = DesktopScheduling.detect { files[$0] }
        #expect(budget.cpus == 3)
        #expect(budget.copyWorkers == 2)
        let unrestricted = DesktopScheduling.detect { $0.hasSuffix("cpu.max") ? nil : files[$0] }
        #expect(unrestricted.cpus == 13)
        #expect(unrestricted.copyWorkers == 3)
        let namespaced = DesktopScheduling.detect {
            $0 == "/sys/fs/cgroup/cpu.max" ? "50000 100000" : files[$0]
        }
        #expect(namespaced.cpus == 1)
        #expect(DesktopScheduling.detect { _ in nil }.cpus == 1)
    }

    @Test func constrainedCPUsKeepAnIndependentCopyLaneAndBoundInteractions() {
        let small = DesktopScheduling(cpus: 1)
        let large = DesktopScheduling(cpus: 32)
        #expect(small.copyWorkers == 2)
        #expect(large.copyWorkers == 4)
        #expect(large.interactionNs(refresh: 16_666_667, remaining: nil) == 2_000_000)
        #expect(large.interactionNs(refresh: 8_000_000, remaining: nil) == 1_000_000)
        #expect(small.interactionNs(refresh: 8_000_000, remaining: nil) == 500_000)
        #expect(large.interactionNs(refresh: 8_000_000, remaining: 400_000) == 300_000)
        #expect(small.interactionNs(refresh: 8_000_000, remaining: 50_000) == 0)
    }
}
