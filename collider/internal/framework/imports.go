package framework

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	digest "github.com/opencontainers/go-digest"
)

// Run the real compile first so an invalid source keeps its own diagnostics.
// The second action uses the same source list (including generated files),
// search paths, SDK and feature settings. emit-imported-modules reports
// explicit active imports, including scoped and attributed forms. Unlike a
// loaded-module trace it excludes implicit and overlay imports. The
// frontends of both start in the driver's place. Where one of them writes
// the module apart from the object, emitted runs once that one has ended.
func (c compilation) swiftActions(ctx context.Context, env *task.Env, cmd process.Command, args, files []string, work string, emitted func(context.Context, io.Writer) error) error {
	compile := cmd
	compile.Args = append(slices.Clone(args), files...)
	actions := []task.Action{{Name: c.task() + ".compile", Class: task.Compile, Command: compile}}
	if c.Package == "" {
		cmd.Args = importArguments(args, files, filepath.Join(work, "swift-imports"))
		actions = append(actions, task.Action{Name: c.task() + ".imports", After: []string{actions[0].Name}, Command: cmd})
	}
	var frontends []task.Action
	for _, action := range actions {
		started, err := starts(action)
		if err != nil {
			return err
		}
		frontends = append(frontends, started...)
	}
	module := c.task() + ".module"
	if emitted != nil && slices.ContainsFunc(frontends, func(action task.Action) bool { return action.Name == module }) {
		frontends = append(frontends, task.Action{Name: c.task() + ".offer", After: []string{module}, Class: task.Package, Func: emitted})
	}
	return env.Execute(ctx, frontends)
}

func importArguments(flags, files []string, output string) []string {
	args := []string{"-emit-imported-modules", "-o", output}
	for i := 0; i < len(flags); i++ {
		switch flags[i] {
		case "-c", "-wmo", "-enable-batch-mode", "-no-verify-emitted-module-interface", "-no-emit-module-separately-wmo", "-avoid-emit-module-source-info":
		case "-driver-batch-count", "-emit-module-path", "-emit-module-interface-path",
			"-emit-package-module-interface-path", "-emit-private-module-interface-path", "-o", "-output-file-map":
			i++
		default:
			args = append(args, flags[i])
		}
	}
	return append(args, files...)
}

// Header dependencies come from Clang's depfiles. A transitive include
// through another module's public header is not a Swift import.
func (c compilation) headerReads(directory string, count int) error {
	var names []string
	for i := 0; i < count; i++ {
		data, err := os.ReadFile(filepath.Join(directory, fmt.Sprintf("headers-%d.d", i)))
		if err != nil {
			return err
		}
		paths := string(data)
		if c.Role == role.Windows {
			// Clang on Windows can write native separators in its Make
			// depfiles, optionally escaped. Task names contain neither
			// whitespace nor backslashes.
			paths = strings.NewReplacer(`\\`, "/", `\`, "/").Replace(paths)
		}
		for _, dep := range c.Dependencies {
			if strings.Contains(paths, "/imports/"+c.compileTask(dep.Module)+"/") {
				names = append(names, dep.Module)
			}
		}
	}
	return os.WriteFile(filepath.Join(directory, "header-imports"), []byte(strings.Join(names, "\n")), 0644)
}

func normalized(names []string) []byte {
	slices.Sort(names)
	return []byte(strings.Join(slices.Compact(names), "\n") + "\n")
}

// checked records a small, independently hashed output. Its expected
// contents depend on direct edges. Compile keys still depend on the
// search closure, allowing a declaration-only change to recheck a hit.
func (build Build) checked(m Module, c compilation, t task.Task) task.Task {
	if m.Package != "" || m.Kind == SystemLibrary {
		return t
	}
	var direct []string
	for _, edge := range m.Imports {
		if edge.Use == "" && on(edge.Platforms, build.Platform()) && build.Graph.Module(edge.Name).Kind != Executable {
			direct = append(direct, edge.Name)
		}
	}
	want := normalized(direct)
	expected := digest.FromBytes(want).String()
	t.Outputs = append(t.Outputs, "imports")
	check := func(data []byte) error {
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
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		return check(data)
	}
	t.Run = func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
		outputs, err := c.run(ctx, env, directory)
		if err != nil {
			return nil, err
		}
		raw, err := os.ReadFile(filepath.Join(directory, "swift-imports"))
		if os.IsNotExist(err) && (c.Kind == CLibrary || c.Kind == Executable) {
			raw, err = os.ReadFile(filepath.Join(directory, "header-imports"))
		}
		if err != nil {
			return nil, err
		}
		// Only modules on this compile's private search path are
		// catalog dependencies. System and toolchain imports stay external.
		var observed []string
		for _, name := range strings.Fields(string(raw)) {
			if slices.ContainsFunc(c.Dependencies, func(d dependency) bool { return d.Module == name }) {
				observed = append(observed, name)
			}
		}
		data := normalized(observed)
		if string(data) != string(want) {
			return nil, check(data)
		}
		path := filepath.Join(directory, "imports.txt")
		if err := os.WriteFile(path, data, 0644); err != nil {
			return nil, err
		}
		outputs["imports"] = path
		return outputs, nil
	}
	return t
}
