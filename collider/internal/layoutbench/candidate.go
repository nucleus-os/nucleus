package layoutbench

import (
	"context"
	"os"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/layoutbench/reference"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const candidate = "LayoutCandidateBenchmarks"

// candidateFixtures are the traces whose rules the candidate implements.
var candidateFixtures = []string{"feed32", "tree341", "tree", "siblings4", "siblings256", "cold", "limits", "percentages", "wrap", "words"}

// CandidateTask compares a possible replacement for the solver core with
// the current one and the references, whose products Tasks declares. It
// stays outside the ranked lanes because the candidate has no view
// construction or delivery to rank.
func CandidateTask(build framework.Build) task.Task {
	name := "benchmark.layout-candidate." + build.Role
	split := solveBuild(build)
	var needs []string
	for _, unit := range build.RuntimeLibraries([]string{candidate}) {
		needs = append(needs, build.LinkTask(unit))
	}
	for _, unit := range split.RuntimeLibraries([]string{swift}) {
		needs = append(needs, split.LinkTask(unit))
	}
	runners := []runner{
		{"Candidate", build.ProductTask(candidate), "bin/" + candidate, nil},
		{solver, split.ProductTask(swift), "bin/" + swift, nil},
		{"taffy-unrounded", reference.Product(build.Role, "taffy").Name, "taffy", []string{"--unrounded"}},
		{"starlight", reference.Product(build.Role, "starlight").Name, "starlight", nil},
	}
	for _, r := range runners {
		needs = append(needs, r.producer)
	}
	return runTask(task.Task{
		Name: name, Role: build.Role, Configuration: build.Configuration.Name, Group: "benchmark", Measures: true,
		Recipe: identity.Module + "/internal/layoutbench", Needs: needs, Tools: build.RequiredTools(),
		Outputs: []string{"summary", "samples"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			inputs := identity.Inputs{Consumed: map[string]string{}, Arguments: []string{os.Getenv("NUCLEUS_LAYOUT_RUN")}}
			return inputs, framework.Consume(env, inputs.Consumed, "tree", needs...)
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			run, err := executor(ctx, env, dir, name, build, needs, "", false)
			if err != nil {
				return nil, err
			}
			fixtures := slices.DeleteFunc(workloads(), func(f fixture) bool { return !slices.Contains(candidateFixtures, f.name) })
			files, err := measure(dir, build.Role, runners, fixtures, []string{"verify", "measure"}, false, run)
			delete(files, "memory")
			return files, err
		},
	})
}
