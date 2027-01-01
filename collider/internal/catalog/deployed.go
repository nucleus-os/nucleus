package catalog

import (
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swifttesting"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// deployedTests repeat a Linux test lane over programs built as the desktop
// ships: test.deployed-SUITE runs what test.SUITE runs. Each suite is one
// image with its frameworks, Swift Testing and the Swift runtime, so a
// fault of optimizing across modules shows. The session lanes already run
// the deployed programs themselves.
func deployedTests(graph framework.Graph, patterns []string) []task.Task {
	var tasks []task.Task
	prebuilt := skia.Prebuilt(skia.Linux).Name
	for _, lane := range Lanes(graph, framework.Release, prebuilt, "") {
		suite, test := strings.CutPrefix(lane.Name, "test.")
		lane.Name = "test.deployed-" + suite
		if !test || lane.Build.Role != role.Linux || lane.Runtime != "" || !slices.Contains(patterns, lane.Name) {
			continue
		}
		lane.Build.Configuration = framework.DeployedTests(swifttesting.Static)
		tasks = Merge(tasks, lane.Build.Tasks(lane.Roots()))
		tasks = append(tasks, lane.Task())
	}
	return tasks
}
