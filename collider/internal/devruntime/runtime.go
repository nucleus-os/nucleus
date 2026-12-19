// Package devruntime builds the Linux development runtime that collider run
// launches: the nucleus command, the compositor, the shell, and the PAM
// helper, in the prefix layout nucleus session expects.
package devruntime

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/layoutbench"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/notices"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/devruntime"

// sessionPackage holds the session's host integration.
const sessionPackage = "desktop/session/packaging"

// executable is a runtime module and where the prefix holds it.
type executable struct{ module, path string }

var sessionExecutables = []executable{
	{"NucleusCompositor", "bin/NucleusCompositor"},
	{"SessionCommand", "bin/nucleus"},
	{"WaylandShmWorker", "bin/WaylandShmWorker"},
	{"GPUPerformanceService", "libexec/nucleus-gpu-performance"},
}

var shellExecutables = []executable{
	{"NucleusShell", "bin/NucleusShell"},
	{"NucleusShellPamHelper", "libexec/NucleusShellPamHelper"},
}

type integrationFile struct{ source, path string }

// sessionFiles are copied from the session package into the prefix.
var sessionFiles = []integrationFile{
	{"nucleus-wayland.desktop", "share/nucleus/host-integration/wayland/nucleus.desktop.in"},
	{"nucleus-gpu-performance.socket", "share/nucleus/host-integration/systemd/nucleus-gpu-performance.socket"},
	{"nucleus-gpu-performance.service.in", "share/nucleus/host-integration/systemd/nucleus-gpu-performance.service.in"},
}

var shellFiles = []integrationFile{
	{"nucleus.pam.in", "share/nucleus/host-integration/pam/nucleus.pam.in"},
}

// Selection is how a runtime is built.
type Selection struct {
	// Debug builds the runtime without optimization, for stepping through
	// it in a debugger.
	Debug bool
	// Tracy compiles the Tracy client in, so a profiler can connect.
	Tracy bool
	// Sanitizer instruments the runtime: address, thread, or undefined.
	Sanitizer string
	// Static links each program, its frameworks and the Swift runtime into
	// one image, optimized across modules.
	Static bool
}

// configuration is the framework configuration the selection builds in.
func (s Selection) configuration() (framework.Configuration, error) {
	configuration := framework.Release
	switch {
	case s.Static && (s.Debug || s.Sanitizer != ""):
		return framework.Configuration{}, fmt.Errorf("a static runtime is optimized and not sanitized")
	case s.Static:
		configuration = layoutbench.Static(framework.Release)
	case s.Sanitizer != "" && s.Debug:
		return framework.Configuration{}, fmt.Errorf("a sanitized runtime is already unoptimized")
	case s.Sanitizer != "":
		index := slices.IndexFunc(framework.Sanitized, func(c framework.Configuration) bool { return c.Sanitizer == s.Sanitizer })
		if index < 0 {
			return framework.Configuration{}, fmt.Errorf("no sanitizer %q", s.Sanitizer)
		}
		configuration = framework.Sanitized[index]
	case s.Debug:
		configuration = framework.Debug
	}
	if s.Tracy {
		configuration = configuration.Traced()
	}
	return configuration, nil
}

// Name is the selection's task name.
func (s Selection) Name() string {
	parts := []string{"runtime"}
	if s.Debug {
		parts = append(parts, "debug")
	}
	if s.Tracy {
		parts = append(parts, "tracy")
	}
	if s.Sanitizer != "" {
		parts = append(parts, s.Sanitizer)
	}
	if s.Static {
		parts = append(parts, "static")
	}
	return strings.Join(parts, ".") + "." + role.Linux
}

func (s Selection) arguments() []string {
	configuration := "release"
	if s.Debug {
		configuration = "debug"
	}
	arguments := []string{"configuration=" + configuration}
	if s.Tracy {
		arguments = append(arguments, "tracy")
	}
	if s.Sanitizer != "" {
		arguments = append(arguments, "sanitize="+s.Sanitizer)
	}
	if s.Static {
		arguments = append(arguments, "static")
	}
	return arguments
}

// ShellName identifies the independently installable native shell.
func (s Selection) ShellName() string {
	return "shell." + s.Name()
}

// Tasks builds two self-contained prefixes. Shared frameworks compile once,
// but neither archive depends on the other product's private libraries.
func Tasks(graph framework.Graph, s Selection, skia string) ([]task.Task, error) {
	configuration, err := s.configuration()
	if err != nil {
		return nil, err
	}
	build := framework.Build{Graph: graph, Configuration: configuration, Role: role.Linux, Skia: skia}
	all := slices.Concat(sessionExecutables, shellExecutables)
	tasks := build.Tasks(roots(all))
	return append(tasks,
		s.prefix(build, s.Name(), sessionExecutables, sessionFiles),
		s.prefix(build, s.ShellName(), shellExecutables, shellFiles)), nil
}

func roots(executables []executable) []string {
	var modules []string
	for _, e := range executables {
		modules = append(modules, e.module)
	}
	return modules
}

func (s Selection) prefix(build framework.Build, name string, executables []executable, files []integrationFile) task.Task {
	scope := notices.Shell
	if name == s.Name() {
		scope = notices.Compositor
	}
	built := build.Tasks(roots(executables))
	var needs []string
	if s.Static {
		for _, module := range roots(executables) {
			needs = append(needs, build.ProductTask(module))
		}
	} else {
		for _, t := range built {
			if t.Outputs[0] == "tree" {
				needs = append(needs, t.Name)
			}
		}
	}
	var modules, interfaces []string
	for _, module := range build.Graph.Closure(roots(executables), build.Platform()) {
		if build.Graph.Module(module).Public && !s.Static {
			modules = append(modules, module)
			interfaces = append(interfaces, build.CompileTask(module))
		}
	}
	// The prefix carries the Swift runtime, which it reads from the
	// toolchain's tree.
	return linuxroot.Toolchain.Reads(task.Task{
		Name:    name,
		Role:    role.Linux,
		Group:   build.Configuration.Group,
		Needs:   slices.Concat(needs, interfaces),
		Recipe:  recipe,
		Outputs: []string{"runtime"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			if err := framework.Consume(env, consumed, "interface", interfaces...); err != nil {
				return identity.Inputs{}, err
			}
			for _, producer := range needs {
				digest, err := env.Digest(producer, "tree")
				if err != nil {
					return identity.Inputs{}, err
				}
				consumed[producer] = digest
			}
			paths := notices.Inputs(scope)
			for _, f := range files {
				paths = append(paths, filepath.Join(sessionPackage, f.source))
			}
			sources, err := identity.GitSources(ctx, env.Workspace, paths)
			return identity.Inputs{Arguments: append(s.arguments(), modules...), Sources: sources, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			stage := filepath.Join(directory, "prefix")
			lib := filepath.Join(stage, "lib")
			if err := os.MkdirAll(lib, 0755); err != nil {
				return nil, err
			}
			// Every framework library, then the Swift runtime, which the
			// toolchain carries outside any product.
			for _, producer := range needs {
				tree, err := env.Tree(ctx, producer)
				if err != nil {
					return nil, err
				}
				if err := installAll(filepath.Join(tree, "lib"), lib); err != nil {
					return nil, err
				}
			}
			// Only the public interface belongs in a development prefix.
			// The compile archive also contains package and private APIs.
			for i, module := range modules {
				input, err := env.Fetch(ctx, interfaces[i], "interface")
				if err != nil {
					return nil, err
				}
				extracted := filepath.Join(directory, module)
				if err := archive.Extract(input, extracted); err != nil {
					return nil, err
				}
				target := filepath.Join(lib, module+".swiftmodule", "x86_64-unknown-linux-gnu.swiftinterface")
				if err := install(filepath.Join(extracted, module+".swiftinterface"), target, 0644); err != nil {
					return nil, err
				}
			}
			toolchain, err := env.Environment(ctx, linuxroot.Swift)
			if err != nil {
				return nil, err
			}
			if !s.Static {
				if err := installAll(filepath.Join(toolchain, "usr", "lib", "swift", "linux"), lib); err != nil {
					return nil, err
				}
			}
			for _, e := range executables {
				tree, err := env.Tree(ctx, build.ProductTask(e.module))
				if err != nil {
					return nil, err
				}
				product := build.Graph.Module(e.module).Product
				if product == "" {
					product = e.module
				}
				if err := install(filepath.Join(tree, "bin", product), filepath.Join(stage, e.path), 0755); err != nil {
					return nil, err
				}
			}
			for _, f := range files {
				if err := install(filepath.Join(env.Workspace, sessionPackage, f.source), filepath.Join(stage, f.path), 0644); err != nil {
					return nil, err
				}
			}
			if err := notices.Install(env.Workspace, filepath.Join(stage, "share", "doc", "nucleus"), scope); err != nil {
				return nil, err
			}
			metadata := "selection=" + strings.Join(s.arguments(), ",") + "\n"
			if err := os.WriteFile(filepath.Join(stage, "share/nucleus/runtime-build.txt"), []byte(metadata), 0644); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "runtime.tar")
			return map[string]string{"runtime": output}, archive.Write(stage, output)
		},
	})
}

// installAll copies the shared libraries in from into to.
func installAll(from, to string) error {
	entries, err := os.ReadDir(from)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if entry.Type().IsRegular() && strings.Contains(entry.Name(), ".so") {
			if err := install(filepath.Join(from, entry.Name()), filepath.Join(to, entry.Name()), 0755); err != nil {
				return err
			}
		}
	}
	return nil
}

func install(from, to string, mode os.FileMode) error {
	data, err := os.ReadFile(from)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(to), 0755); err != nil {
		return err
	}
	return os.WriteFile(to, data, mode)
}
