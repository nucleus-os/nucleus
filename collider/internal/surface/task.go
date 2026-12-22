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

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/wincross"
	"github.com/nucleus-os/nucleus/collider/internal/winroot"
)

// Report loads all public interfaces of a platform together. Passing the entire
// set to each digester amortizes the cost of loading Swift and the system SDK.
func Report(build framework.Build) task.Task {
	roots := sdk.Products(build.Graph, build.Platform())
	var modules, needs []string
	for _, name := range build.Graph.Closure(roots, build.Platform()) {
		if build.Graph.Module(name).Public {
			modules = append(modules, name)
		}
	}
	slices.Sort(modules)
	for _, name := range modules {
		needs = append(needs, build.CompileTask(name))
	}
	name := "sdk.surface." + build.Role
	if build.Target == framework.Windows && build.Role == role.Linux {
		name = "sdk.surface.windows." + build.Role
	}
	report := task.Task{
		Name: name, Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Needs: needs, Recipe: identity.Module + "/internal/surface", Outputs: []string{"api", "abi"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			if err := framework.Consume(env, consumed, "interface", needs...); err != nil {
				return identity.Inputs{}, err
			}
			in := identity.Inputs{Arguments: modules, Consumed: consumed}
			if build.Target == framework.Windows && build.Role == role.Linux {
				digest, err := wincross.Digest(env.Workspace)
				if err != nil {
					return identity.Inputs{}, err
				}
				in.Tools = map[string]string{"windows-sdk": digest}
			}
			return in, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			interfaces := filepath.Join(directory, "interfaces")
			if err := os.Mkdir(interfaces, 0755); err != nil {
				return nil, err
			}
			// The Linux role's digester is the toolchain tree's, in a root
			// that holds the interfaces and the system modules they import.
			digester := process.Command{Path: linuxroot.SwiftBin + "/swift-api-digester", Dir: directory, Env: linuxroot.SwiftVariables(), Isolated: true}
			var args []string
			if build.Role == role.MacOS {
				// The Mac's digester is the role's Xcode's, by path under a
				// profile that shows the task's directory.
				xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
				if err != nil {
					return nil, err
				}
				root, variables, err := xcode.Action(directory)
				if err != nil {
					return nil, err
				}
				path, err := xcode.Tool("swift-api-digester")
				if err != nil {
					return nil, err
				}
				digester = process.Command{Path: path, Dir: directory, Env: variables, Isolated: true, Root: root}
				args = []string{"-target", macroot.Target, "-sdk", xcode.SDK}
			} else if build.Role == role.Windows {
				installation, err := winroot.Locate(env.Baseline)
				if err != nil {
					return nil, err
				}
				root, variables, err := installation.Action(directory)
				if err != nil {
					return nil, err
				}
				digester = process.Command{Path: installation.Tool("swift-api-digester"), Dir: directory, Env: variables, Isolated: true, Root: root}
				args = []string{"-target", winroot.Target, "-sdk", installation.SDK()}
			} else {
				root, err := linuxroot.Compile.Root(ctx, env)
				if err != nil {
					return nil, err
				}
				digester.Root = root.Write(directory)
				if build.Target == framework.Windows {
					root.Binds = append(root.Binds, wincross.Bind(env.Workspace))
					layout := wincross.Layout()
					digester.Env = append(digester.Env, "INCLUDE="+strings.Join(layout.Headers(), ";"), "LIB="+strings.Join(layout.Libraries(), ";"))
					args = []string{"-target", winroot.Target, "-sdk", layout.SDK, "-resource-dir", layout.Resources}
				}
			}
			args = append(args, "-dump-sdk", "-abort-on-module-fail", "-avoid-location", "-avoid-tool-args", "-swift-version", "6", "-I", interfaces, "-module-cache-path", filepath.Join(directory, "cache"))
			for i, module := range modules {
				tree, err := env.Fetch(ctx, needs[i], "interface")
				if err != nil {
					return nil, err
				}
				stage := filepath.Join(directory, module)
				if err := archive.Extract(tree, stage); err != nil {
					return nil, err
				}
				file := module + ".swiftinterface"
				if err := os.Rename(filepath.Join(stage, file), filepath.Join(interfaces, file)); err != nil {
					return nil, err
				}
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
