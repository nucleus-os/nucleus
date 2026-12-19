package catalog

import (
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/devruntime"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// staticTasks repeat the session lanes over a static runtime, each named
// test.static-LANE: the release test program drives it, so the two lanes
// differ in the runtime alone. Only lanes the patterns name exactly are
// declared. The toolchain has no static Testing library, so no suite's own
// program can hold a static Swift runtime.
func staticTasks(graph framework.Graph, skia string, patterns []string) []task.Task {
	var tasks []task.Task
	selection := devruntime.Selection{Static: true}
	for _, lane := range Lanes(graph, framework.Release, skia, "") {
		name := "test.static-" + strings.TrimPrefix(lane.Name, "test.")
		if lane.Runtime == "" || !slices.Contains(patterns, name) {
			continue
		}
		lane.Name, lane.Runtime, lane.Shell = name, selection.Name(), selection.ShellName()
		runtime, err := devruntime.Tasks(graph, selection, skia)
		if err != nil {
			panic(err)
		}
		tasks = Merge(tasks, runtime)
		tasks = Merge(tasks, lane.Build.Tasks(lane.Roots()))
		tasks = append(tasks, lane.Task())
	}
	return tasks
}
