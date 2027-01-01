package catalog

import (
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swifttesting"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Hosted CI builds the whole catalog, and most suites cannot compile against
// the SDK's build, which has no test access. The catalog holds the ones that
// a lane runs on it and no others, and still builds every suite for tests.
func TestOnlyWhatALaneRunsBuildsWithoutTestAccess(t *testing.T) {
	graph := Graph()
	named := map[string]bool{}
	for _, declared := range Tasks(framework.Release) {
		named[declared.Name] = true
	}
	for _, module := range graph.Modules {
		if module.Kind != framework.TestSuite || !slices.Contains(graph.Roots(framework.MacOS), module.Name) {
			continue
		}
		build := framework.Build{Graph: graph, Role: role.MacOS, Configuration: framework.Release}
		if suite := build.ProductTask(module.Name); !named[suite] {
			t.Errorf("the catalog lacks %s", suite)
		}
		build.Configuration = sdkConfiguration
		if suite, runs := build.ProductTask(module.Name), slices.Contains(displayTests, module.Name); named[suite] != runs {
			t.Errorf("the catalog holds %s: %v, a lane runs it: %v", suite, named[suite], runs)
		}
	}
}

// The deployed suites and the Tracy runtimes resolve by exact name with every
// producer before its reader, and a hosted plan holds neither.
func TestLocalLanesResolveOnlyByName(t *testing.T) {
	for name, needs := range map[string]string{
		"test.deployed-CompositorServerTests.linux-x86_64": swifttesting.Static,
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
