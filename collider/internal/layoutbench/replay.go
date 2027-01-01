package layoutbench

import (
	"context"
	"fmt"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Replay the shaped label edits without timing, wrapping or a UI host.
// The separate paragraph in the client receives a width-sensitive proposal.
func replay(build framework.Build, shaping string) task.Task {
	const client = "LayoutShapingReplay"
	name := "layout.replay." + build.Role
	product := build.ProductTask(client)
	needs := []string{product, shaping}
	for _, unit := range build.RuntimeLibraries([]string{client}) {
		needs = append(needs, build.LinkTask(unit))
	}
	f := shapedWords()
	args := []string{strconv.Itoa(len(f.nodes) - 1)}
	for _, node := range f.nodes[1:] {
		args = append(args, strconv.Itoa(node.width))
	}
	for _, step := range slices.Concat(f.initial, f.cycle) {
		args = append(args, strconv.Itoa(step.viewport), strconv.Itoa(len(step.changes)))
		for _, change := range step.changes {
			args = append(args, strconv.Itoa(change.index-1), strconv.Itoa(change.width))
		}
	}
	return runTask(task.Task{
		Name: name, Role: build.Role, Configuration: build.Configuration.Name,
		Recipe: identity.Module + "/internal/layoutbench", Needs: needs, Tools: build.RequiredTools(), Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			inputs := identity.Inputs{Arguments: args, Consumed: map[string]string{}}
			return inputs, framework.Consume(env, inputs.Consumed, "tree", needs...)
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			chain, err := runEnvironment(ctx, build, env, dir)
			if err != nil {
				return nil, err
			}
			trees := map[string]string{}
			for _, need := range needs {
				tree, err := env.Tree(ctx, need)
				if err != nil {
					return nil, err
				}
				trees[need] = tree
			}
			record := filepath.Join(dir, "calls.csv")
			command := process.Command{
				Path: filepath.Join(trees[product], "bin", client), Dir: dir, Isolated: chain.Isolated, Root: chain.Root,
				Args: append([]string{record}, args...), Env: slices.Concat(chain.Variables, chain.RuntimeVariables),
			}
			command.Env = append(command.Env, "LAYOUT_FONT="+filepath.Join(trees[shaping], "Roboto.ttf"),
				"LAYOUT_LABELS="+strings.Join(labels, "\n"), "LAYOUT_ADVANCES="+fmt.Sprint(advances))
			loadLibraries(&command, []string{filepath.Join(trees[shaping], "shape")}, build.Role == role.Linux)
			err = env.Execute(ctx, []task.Action{{Name: name + ".check", Class: task.Test, Command: command}})
			return map[string]string{"record": record}, err
		},
	})
}
