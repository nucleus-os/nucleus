package framework

import (
	"context"
	"fmt"
	"os"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	digest "github.com/opencontainers/go-digest"
)

// importArguments has the driver write to output which modules files import,
// under the flags of their compile.
func importArguments(flags, files []string, output string) []string {
	args := []string{"-emit-imported-modules", "-o", output}
	for i := 0; i < len(flags); i++ {
		switch flags[i] {
		case "-c", "-wmo", "-enable-batch-mode", "-no-verify-emitted-module-interface", "-no-emit-module-separately-wmo", "-avoid-emit-module-source-info":
		case "-driver-batch-count", "-emit-module-path", "-emit-module-interface-path",
			"-emit-package-module-interface-path", "-emit-private-module-interface-path", "-o":
			i++
		default:
			args = append(args, flags[i])
		}
	}
	return append(args, files...)
}

// checked adds a small, independently hashed output that names the modules
// the sources import. Its expected contents depend on direct edges. Compile
// keys still depend on the search closure, allowing a declaration-only change
// to recheck a hit. The check fails a compile and changes no output, so it is
// no part of the recipe.
func (build Build) checked(m Module, c compilation, t task.Task) task.Task {
	if !c.evident() {
		return t
	}
	var direct []string
	for _, edge := range m.Imports {
		if edge.Use == "" && on(edge.Platforms, build.Platform()) && build.Graph.Module(edge.Name).Kind != Executable {
			direct = append(direct, edge.Name)
		}
	}
	expected := digest.FromBytes(compile.Evidence(direct)).String()
	t.Outputs = append(t.Outputs, "imports")
	check := func(path string) error {
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if digest.FromBytes(data).String() == expected {
			return nil
		}
		actual := strings.Fields(string(data))
		for _, name := range actual {
			if !slices.Contains(direct, name) {
				return fmt.Errorf("%s: direct import of %s is undeclared on %s", c.Module, name, c.Role)
			}
		}
		for _, name := range direct {
			if !slices.Contains(actual, name) {
				return fmt.Errorf("%s: unused direct dependency %s on %s", c.Module, name, c.Role)
			}
		}
		return fmt.Errorf("%s: invalid import evidence", c.task())
	}
	t.Verify = func(outputs map[string]string, read func(string) (string, error)) error {
		if outputs["imports"] == expected {
			return nil
		}
		if outputs["imports"] == "" {
			return fmt.Errorf("%s: missing import evidence", c.task())
		}
		path, err := read("imports")
		if err != nil {
			return err
		}
		return check(path)
	}
	run := t.Run
	t.Run = func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
		outputs, err := run(ctx, env, directory)
		if err != nil {
			return nil, err
		}
		return outputs, check(outputs["imports"])
	}
	return t
}
