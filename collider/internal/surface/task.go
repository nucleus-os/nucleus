// Package surface measures the API and ABI a native SDK client can import.
package surface

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wincross"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winlayout"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

// public are the modules a client of the platform's SDK can import, in name
// order, and the task that compiles each.
func public(build framework.Build) (modules, needs []string) {
	roots := sdk.Products(build.Graph, build.Platform())
	for _, name := range build.Graph.Closure(roots, build.Platform()) {
		if build.Graph.Module(name).Public {
			modules = append(modules, name)
		}
	}
	slices.Sort(modules)
	for _, name := range modules {
		needs = append(needs, build.CompileTask(name))
	}
	return modules, needs
}

// taskName is prefix's task for the build's platform.
func taskName(prefix string, build framework.Build) string {
	if build.Target == framework.Windows && build.Role == role.Linux {
		return prefix + "windows." + build.Role
	}
	return prefix + build.Role
}

// systemTools names the system SDK a cross build reads.
func systemTools(env *task.Env, build framework.Build) (map[string]string, error) {
	if build.Target != framework.Windows || build.Role != role.Linux {
		return nil, nil
	}
	digest, err := wincross.Digest(env.Workspace)
	return map[string]string{"windows-sdk": digest}, err
}

// swiftTool runs one of the role's Swift tools confined to directory, and
// gives the arguments that name the build's target and system SDK.
func swiftTool(ctx context.Context, env *task.Env, build framework.Build, directory, name string) (process.Command, []string, error) {
	switch build.Role {
	case role.MacOS:
		// The Mac's tool is the role's Xcode's, by path under a profile
		// that shows the task's directory.
		xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
		if err != nil {
			return process.Command{}, nil, err
		}
		root, variables, err := xcode.Action(directory)
		if err != nil {
			return process.Command{}, nil, err
		}
		path, err := xcode.Tool(name)
		return process.Command{Path: path, Dir: directory, Env: variables, Isolated: true, Root: root},
			[]string{"-target", macroot.Target, "-sdk", xcode.SDK}, err
	case role.Windows:
		installation, err := winroot.Locate(env.Baseline)
		if err != nil {
			return process.Command{}, nil, err
		}
		root, variables, err := installation.Action(directory)
		return process.Command{Path: installation.Tool(name), Dir: directory, Env: variables, Isolated: true, Root: root},
			[]string{"-target", winlayout.Target, "-sdk", installation.SDK()}, err
	}
	// The Linux role's tool is the toolchain tree's, in a root that holds
	// the interfaces and the system modules they import.
	root, err := linuxroot.Compile.Root(ctx, env)
	if err != nil {
		return process.Command{}, nil, err
	}
	command := process.Command{Path: linuxroot.SwiftBin + "/" + name, Dir: directory, Env: linuxroot.SwiftVariables(), Isolated: true, Root: root.Write(directory)}
	if build.Target != framework.Windows {
		return command, nil, nil
	}
	root.Binds = append(root.Binds, wincross.Bind(env.Workspace))
	layout := wincross.Layout()
	command.Env = append(command.Env, "INCLUDE="+strings.Join(layout.Headers(), ";"), "LIB="+strings.Join(layout.Libraries(), ";"))
	return command, []string{"-target", winlayout.Target, "-sdk", layout.SDK, "-resource-dir", layout.Resources}, nil
}

// stageInterfaces collects each module's public interface in one directory,
// as a client's compiler finds them.
func stageInterfaces(ctx context.Context, env *task.Env, modules, needs []string, directory string) (string, error) {
	interfaces := filepath.Join(directory, "interfaces")
	if err := os.Mkdir(interfaces, 0755); err != nil {
		return "", err
	}
	for i, module := range modules {
		if err := stage(ctx, env, needs[i], "interface", module+".swiftinterface", filepath.Join(directory, module+"-interface"), interfaces); err != nil {
			return "", err
		}
	}
	return interfaces, nil
}

// stage moves one file of a producer's output into destination.
func stage(ctx context.Context, env *task.Env, producer, slot, file, scratch, destination string) error {
	tree, err := env.Fetch(ctx, producer, slot)
	if err != nil {
		return err
	}
	if err := archive.Extract(tree, scratch); err != nil {
		return err
	}
	return os.Rename(filepath.Join(scratch, file), filepath.Join(destination, file))
}

// Report loads all public interfaces of a platform together. Passing the entire
// set to each digester amortizes the cost of loading Swift and the system SDK.
func Report(build framework.Build) task.Task {
	modules, needs := public(build)
	name := taskName("sdk.surface.", build)
	report := task.Task{
		Name: name, Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: needs, Recipe: identity.Module + "/internal/surface", Outputs: []string{"api", "abi"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			if err := framework.Consume(env, consumed, "interface", needs...); err != nil {
				return identity.Inputs{}, err
			}
			tools, err := systemTools(env, build)
			return identity.Inputs{Arguments: modules, Consumed: consumed, Tools: tools}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			interfaces, err := stageInterfaces(ctx, env, modules, needs, directory)
			if err != nil {
				return nil, err
			}
			digester, args, err := swiftTool(ctx, env, build, directory, "swift-api-digester")
			if err != nil {
				return nil, err
			}
			args = append(args, "-dump-sdk", "-abort-on-module-fail", "-avoid-location", "-avoid-tool-args", "-swift-version", "6", "-I", interfaces, "-module-cache-path", filepath.Join(directory, "cache"))
			for _, module := range modules {
				args = append(args, "-module", module)
			}
			outputs := map[string]string{}
			var actions []task.Action
			for _, mode := range []string{"api", "abi"} {
				outputs[mode] = filepath.Join(directory, mode+".json")
				flags := append(slices.Clone(args), "-o", outputs[mode])
				action := task.Action{Name: name + "." + mode}
				if mode == "abi" {
					flags = append(flags, "-abi")
					action.After = []string{name + ".api"}
				}
				action.Command = digester
				action.Command.Args = flags
				actions = append(actions, action)
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			for _, mode := range []string{"api", "abi"} {
				data, err := os.ReadFile(outputs[mode])
				if err != nil {
					return nil, err
				}
				if err := verify(data, modules); err != nil {
					return nil, fmt.Errorf("%s %s: %w", name, mode, err)
				}
			}
			return outputs, nil
		},
	}
	if build.Role == role.Linux {
		return linuxroot.Compile.Reads(report)
	}
	report.Tools = build.RequiredTools()
	return report
}

// A facade with only re-exports still has import nodes. Extensions of
// system types can also contribute nodes owned by their original module.
func verify(data []byte, modules []string) error {
	var report struct {
		ABIRoot struct {
			Children []struct{ ModuleName string }
		}
	}
	if err := json.Unmarshal(data, &report); err != nil {
		return err
	}
	seen := map[string]bool{}
	for _, node := range report.ABIRoot.Children {
		seen[node.ModuleName] = true
	}
	for _, module := range modules {
		if !seen[module] {
			return fmt.Errorf("digester omitted public module %s", module)
		}
	}
	return nil
}
