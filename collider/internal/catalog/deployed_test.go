package catalog

import (
	"slices"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/swifttesting"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// The deployed suites, the timing lane and the Tracy runtimes resolve by exact name with every
// producer before its reader, and a hosted plan holds neither.
func TestLocalLanesResolveOnlyByName(t *testing.T) {
	for name, needs := range map[string]string{
		"test.deployed-CompositorServerTests.linux-x86_64": swifttesting.Static,
		"test.session-timing.linux-x86_64":                 "",
		"runtime.tracy.linux-x86_64":                       "",
		"shell.runtime.tracy.linux-x86_64":                 "",
	} {
		named := func(tasks []task.Task, name string) bool {
			return slices.ContainsFunc(tasks, func(candidate task.Task) bool { return candidate.Name == name })
		}
		if named(Tasks(framework.Release), name) || named(Local(framework.Release, []string{"*"}), name) {
			t.Errorf("%s resolves without being named", name)
		}
		tasks := Local(framework.Release, []string{name})
		if !named(tasks, name) || needs != "" && !named(tasks, needs) {
			t.Errorf("%s does not resolve with its producers", name)
		}
		seen := map[string]bool{}
		for _, declared := range tasks {
			for _, need := range declared.Needs {
				if !seen[need] {
					t.Errorf("%s: %s precedes its producer %s", name, declared.Name, need)
				}
			}
			seen[declared.Name] = true
		}
	}
}
