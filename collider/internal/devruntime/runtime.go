// Package devruntime builds the Linux development runtime that collider run
// launches: the session, its services, the compositor, and the shell, in
// the prefix layout nucleus-session expects.
package devruntime

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/swiftbuild"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpkg"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/devruntime"

// sessionPackage holds the session launcher and its host integration.
const sessionPackage = "compositor/packages/session"

// executable is a runtime product, the target it builds from, and where the
// prefix holds it.
type executable struct{ product, target, path string }

var executables = []executable{
	{"NucleusCompositor", "NucleusCompositor", "bin/NucleusCompositor"},
	{"NucleusShell", "NucleusShell", "bin/NucleusShell"},
	{"nucleus", "NucleusControlCLI", "bin/nucleus"},
	{"NucleusSessionSupervisor", "NucleusSessionSupervisor", "libexec/NucleusSessionSupervisor"},
	{"NucleusConfigService", "NucleusConfigServiceExecutable", "libexec/NucleusConfigService"},
	{"NucleusControlService", "NucleusControlServiceExecutable", "libexec/NucleusControlService"},
	{"NucleusShellPamHelper", "NucleusShellPamHelper", "libexec/NucleusShellPamHelper"},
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
	Release bool
	// Tracy compiles the Tracy client in, so a profiler can connect.
	Tracy bool
	// Sanitizer is a SwiftPM sanitizer, or empty.
	Sanitizer string
}

// Name is the selection's task name.
func (s Selection) Name() string {
	parts := []string{"runtime", "debug"}
	if s.Release {
		parts[1] = "release"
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
	configuration := "debug"
	if s.Release {
		configuration = "release"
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

// Task builds the runtime for s into a "runtime" tree, from the Linux
// manifest task and Skia prebuilt; tools are the role's declarations it
// compiles against.
func Task(s Selection, manifest, skia string, tools []string) task.Task {
	targets := make([]string, len(executables))
	for i, e := range executables {
		targets[i] = e.target
	}
	closure := func(ctx context.Context, env *task.Env) (swiftpkg.Closure, error) {
		path, err := env.Fetch(ctx, manifest, "manifest")
		if err != nil {
			return swiftpkg.Closure{}, err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return swiftpkg.Closure{}, err
		}
		return swiftpkg.TargetClosure(bytes.NewReader(data), swiftbuild.Platform(role.Linux), targets)
	}
	return task.Task{
		Name:    s.Name(),
		Role:    role.Linux,
		Needs:   []string{manifest, skia},
		Recipe:  recipe,
		Outputs: []string{"runtime"},
		Tools:   append([]string{"swift"}, tools...),
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			reached, err := closure(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			paths, err := reached.SourcePaths()
			if err != nil {
				return identity.Inputs{}, err
			}
			paths = append(append([]string{"Package.swift", "Package.resolved", sessionPackage}, paths...), swiftpkg.LocalPackages...)
			sources, err := identity.GitSources(ctx, env.Workspace, paths)
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(skia, "tree")
			return identity.Inputs{Arguments: s.arguments(), Sources: sources, Consumed: map[string]string{"skia": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := swiftpkg.CheckLocalPackages(ctx, env.Workspace); err != nil {
				return nil, err
			}
			skiaTree, err := env.Tree(ctx, skia)
			if err != nil {
				return nil, err
			}
			swift, variables, err := swiftbuild.Toolchain(role.Linux, env.Workspace)
			if err != nil {
				return nil, err
			}
			configuration := "debug"
			if s.Release {
				configuration = "release"
			}
			scratch := filepath.Join(env.Workspace, ".nucleus", "swiftpm", strings.TrimSuffix(s.Name(), "."+role.Linux))
			common := []string{"--package-path", env.Workspace, "--scratch-path", scratch, "--configuration", configuration}
			if s.Sanitizer != "" {
				common = append(common, "--sanitize="+s.Sanitizer)
			}
			flags := swiftbuild.NativeFlags(role.Linux, swift, skiaTree)
			if s.Tracy {
				flags = append(flags, "-Xcc", "-DTRACY_ENABLE", "-Xcxx", "-DTRACY_ENABLE")
			}
			if s.Sanitizer == "undefined" {
				flags = append(flags, "-Xlinker", "-lubsan")
			}
			actions := []task.Action{{
				Name: s.Name() + ".resolve",
				Command: process.Command{
					Path: swift, Dir: env.Workspace, Env: variables,
					Args: append([]string{"package"}, append(common[:4:4], "--only-use-versions-from-resolved-file", "resolve")...),
				},
			}}
			previous := actions[0].Name
			for _, e := range executables {
				args := append(append([]string{"build"}, common...), "--disable-automatic-resolution", "--product", e.product)
				step := s.Name() + "." + e.product
				actions = append(actions, task.Action{
					Name: step, After: []string{previous}, Exclusive: true,
					Command: process.Command{Path: swift, Args: append(args, flags...), Dir: env.Workspace, Env: variables, Isolated: true},
				})
				previous = step
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			show := exec.CommandContext(ctx, swift, append(append([]string{"build"}, common...), "--show-bin-path")...)
			show.Dir, show.Env = env.Workspace, variables
			bin, err := show.Output()
			if err != nil {
				return nil, fmt.Errorf("%s: locate the build products: %w", s.Name(), err)
			}
			stage := filepath.Join(directory, "prefix")
			for _, e := range executables {
				if err := install(filepath.Join(strings.TrimSpace(string(bin)), e.product), filepath.Join(stage, e.path), 0755); err != nil {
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
