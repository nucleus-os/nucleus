// Package devruntime builds the Linux development runtime that collider run
// launches: the session, its services, the compositor, and the shell, in
// the prefix layout nucleus-session expects.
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
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/devruntime"

// sessionPackage holds the session launcher and its host integration.
const sessionPackage = "compositor/packages/session"

// executable is a runtime module and where the prefix holds it.
type executable struct{ module, path string }

var executables = []executable{
	{"NucleusCompositor", "bin/NucleusCompositor"},
	{"NucleusShell", "bin/NucleusShell"},
	{"NucleusControlCLI", "bin/nucleus"},
	{"NucleusSessionSupervisor", "libexec/NucleusSessionSupervisor"},
	{"NucleusConfigServiceExecutable", "libexec/NucleusConfigService"},
	{"NucleusControlServiceExecutable", "libexec/NucleusControlService"},
	{"NucleusShellPamHelper", "libexec/NucleusShellPamHelper"},
}

// sessionFiles are copied from the session package into the prefix.
var sessionFiles = []struct {
	source, path string
	executable   bool
}{
	{"nucleus-session", "bin/nucleus-session", true},
	{"nucleus-session-validate", "bin/nucleus-session-validate", true},
	{"nucleus@.service", "share/nucleus/host-integration/systemd/nucleus@.service.in", false},
	{"nucleus-wayland.desktop", "share/nucleus/host-integration/wayland/nucleus.desktop.in", false},
	{"nucleus.pam.in", "share/nucleus/host-integration/pam/nucleus.pam.in", false},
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
}

// configuration is the framework configuration the selection builds in.
func (s Selection) configuration() (framework.Configuration, error) {
	configuration := framework.Release
	switch {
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
	return arguments
}

// Tasks are the runtime for s, as a "runtime" tree in the prefix layout,
// and the framework builds it installs; skia is the Linux Skia prebuilt and
// tools the role's declarations the builds read.
func Tasks(s Selection, skia string, tools []string) ([]task.Task, error) {
	graph, err := framework.Declared()
	if err != nil {
		return nil, err
	}
	configuration, err := s.configuration()
	if err != nil {
		return nil, err
	}
	build := framework.Build{Graph: graph, Configuration: configuration, Role: role.Linux, Skia: skia, Tools: tools}
	var modules []string
	for _, e := range executables {
		modules = append(modules, e.module)
	}
	built := build.Tasks(modules)
	var needs []string
	for _, t := range built {
		if t.Outputs[0] == "tree" {
			needs = append(needs, t.Name)
		}
	}
	runtime := task.Task{
		Name:    s.Name(),
		Role:    role.Linux,
		Group:   "runtime",
		Needs:   needs,
		Recipe:  recipe,
		Outputs: []string{"runtime"},
		Tools:   []string{"swift"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			for _, producer := range needs {
				digest, err := env.Digest(producer, "tree")
				if err != nil {
					return identity.Inputs{}, err
				}
				consumed[producer] = digest
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{sessionPackage})
			return identity.Inputs{Arguments: s.arguments(), Sources: sources, Consumed: consumed}, err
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
			swift, _, err := framework.Toolchain(ctx, role.Linux, env.Workspace)
			if err != nil {
				return nil, err
			}
			if err := installAll(filepath.Join(filepath.Dir(filepath.Dir(swift)), "lib", "swift", "linux"), lib); err != nil {
				return nil, err
			}
			for _, e := range executables {
				tree, err := env.Tree(ctx, build.ProductTask(e.module))
				if err != nil {
					return nil, err
				}
				product := graph.Module(e.module).Product
				if product == "" {
					product = e.module
				}
				if err := install(filepath.Join(tree, "bin", product), filepath.Join(stage, e.path), 0755); err != nil {
					return nil, err
				}
			}
			for _, f := range sessionFiles {
				mode := os.FileMode(0644)
				if f.executable {
					mode = 0755
				}
				if err := install(filepath.Join(env.Workspace, sessionPackage, f.source), filepath.Join(stage, f.path), mode); err != nil {
					return nil, err
				}
			}
			metadata := "selection=" + strings.Join(s.arguments(), ",") + "\n"
			if err := os.WriteFile(filepath.Join(stage, "share/nucleus/runtime-build.txt"), []byte(metadata), 0644); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "runtime.tar")
			return map[string]string{"runtime": output}, archive.Write(stage, output)
		},
	}
	return append(built, runtime), nil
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
