package framework

import (
	"context"
	"regexp"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Lower is the lowering, which the comparison applies to every role.
var Lower = lower

// DriverPrefix begins the names of the driver's own commands in a plan that
// WithDriver returns, and Outputs comes in their arguments before the object
// each source compiles to, which the driver reads from a file.
const (
	DriverPrefix = "driver."
	Outputs      = "--"
)

// Drivers keeps the driver commands that lowerings start from, by task.
type Drivers struct {
	mu       sync.Mutex
	commands map[string][]compile.Command
}

// KeepDrivers has every plan derived for the length of a test leave the
// driver's commands it lowered.
func KeepDrivers(t *testing.T) *Drivers {
	kept := &Drivers{commands: map[string][]compile.Command{}}
	starts = func(task string, driver compile.Command, objects []string) ([]compile.Command, error) {
		kept.mu.Lock()
		defer kept.mu.Unlock()
		// Two sides derive one plan.
		if !slices.ContainsFunc(kept.commands[task], func(held compile.Command) bool { return held.Name == driver.Name }) {
			command := driver
			if len(objects) > 0 && driver.Name == compileCommand {
				command.Args = slices.Concat(driver.Args, []string{Outputs}, objects)
			}
			kept.commands[task] = append(kept.commands[task], command)
		}
		return lower(task, driver, objects)
	}
	t.Cleanup(func() { starts = lower })
	return kept
}

// WithDriver adds the driver's commands to plan beside their lowering, which
// expands both alike.
func (kept *Drivers) WithDriver(plan compile.Plan) compile.Plan {
	kept.mu.Lock()
	defer kept.mu.Unlock()
	plan.Commands = slices.Clone(plan.Commands)
	for _, command := range kept.commands[plan.Task] {
		command.Name = DriverPrefix + command.Name
		command.After = slices.Clone(command.After)
		for i, name := range command.After {
			command.After[i] = DriverPrefix + name
		}
		plan.Commands = append(plan.Commands, command)
	}
	return plan
}

// Execute runs plan as the role's executor does.
func Execute(ctx context.Context, env *task.Env, role, directory string, plan compile.Plan) (map[string]string, error) {
	return executors[role].run(ctx, env, directory, plan)
}

// LowerCompile derives the plan of module's compile on any host, with every
// flag its declaration, the configuration and the role give it.
func (build Build) LowerCompile(ctx context.Context, workspace string, baseline role.Baseline, module Module) (compile.Plan, error) {
	build.Skia = "skia"
	var held []identity.Source
	if module.Package == "" {
		var err error
		if held, err = identity.GitSources(ctx, workspace, []string{module.Path}); err != nil {
			return compile.Plan{}, err
		}
	}
	return build.compilation(module).plan(baseline, held, reader(workspace))
}

// PlanPublic derives the plan of the check of a public module's interface.
func (build Build) PlanPublic(baseline role.Baseline, module Module) compile.Plan {
	return build.planPublic(baseline, module)
}

// mapped matches a prefix map of a place. What it puts there is the same on
// every host.
var mapped = regexp.MustCompile(`(@\{[^}]*\}[^=]*)=.*$`)

// HostPaths are the arguments of plan's commands that name a path no place
// stands for, but for those in a Linux root, which is the same on every host.
func HostPaths(plan compile.Plan) []string {
	var found []string
	check := func(args []string) {
		for _, arg := range args {
			arg = mapped.ReplaceAllString(arg, "$1")
			at := strings.TrimLeft(arg, "-IDLF")
			if strings.HasPrefix(at, "/") && len(plan.Layers) == 0 || strings.Contains(arg, `\`) || strings.Contains(arg, ":/") {
				found = append(found, arg)
			}
		}
	}
	for _, command := range plan.Commands {
		check(append([]string{command.Path}, command.Args...))
	}
	if plan.Clang != nil {
		check(append([]string{plan.Clang.Path}, plan.Clang.Args...))
	}
	return found
}
