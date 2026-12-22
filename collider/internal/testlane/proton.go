package testlane

import (
	"context"
	"debug/pe"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/wincross"
	"github.com/nucleus-os/nucleus/collider/internal/winproton"
)

// ProtonLane runs a Windows program the Linux host built under Proton, on
// the tests' GPU and an X server of each run's own, and passes when every
// run exits 0. The program judges itself: the lane reads nothing it prints.
// It needs the checkout's Proton tree and an NVIDIA GPU, so it runs only on
// a host that holds both.
type ProtonLane struct {
	Name string
	// Build is the Windows build that links Executable.
	Build      framework.Build
	Executable string
	Runs       []ProtonRun
	// Consumer names a packaged SDK client's tree. Its runtime stays on
	// this host and is visible only inside the test sandbox.
	Consumer string
	// Suite is set when Executable is a Swift Testing suite. It loads Swift
	// Testing and the runtime as a Consumer does, and takes no selection.
	Suite bool `json:",omitempty"`
	// Seconds bounds each run: a program that hangs fails the lane.
	Seconds int
	// Direct3D12 runs the program over the runner's VKD3D-Proton and DXVK,
	// and refuses one Windows could not start without a Vulkan loader. A run
	// cannot tell: VKD3D-Proton loads the loader itself.
	Direct3D12 bool `json:",omitempty"`
}

// ProtonRun is one run of a ProtonLane's program, in a prefix of its own.
type ProtonRun struct {
	Name string
	Args []string
	// Settings are the prefix's user settings the run starts with.
	Settings []winproton.Setting `json:",omitempty"`
	// WithoutD3D12 hides the optional runtime before process startup.
	WithoutD3D12 bool `json:",omitempty"`
}

// Task runs the program once. Its key reads the program's tree, the runner
// tree and the arguments, so it reruns when any of them changed.
func (lane ProtonLane) Task() task.Task {
	build := lane.Build
	product := lane.Consumer
	if product == "" {
		product = build.ProductTask(lane.Executable)
	}
	runtime := func(env *task.Env) string {
		return filepath.Join(env.Workspace, wincross.Directory, "runtime")
	}
	dynamic := lane.Consumer != "" || lane.Suite
	testing := func(env *task.Env) string {
		return filepath.Join(env.Workspace, wincross.Directory, wincross.Testing, "bin64")
	}
	arguments := func() ([]string, error) {
		described, err := json.Marshal(struct {
			Lane, Executable, Proton string
			Runs                     []ProtonRun
			Seconds                  int
			Direct3D12               bool `json:",omitempty"`
		}{lane.Name, lane.Executable, winproton.Tree, lane.Runs, lane.Seconds, lane.Direct3D12})
		return []string{string(described)}, err
	}
	return task.Task{
		Name: lane.Name, Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name,
		Hardware: "an NVIDIA GPU's DRM render node and the checkout's Proton tree",
		Needs:    []string{product}, Recipe: identity.Module + "/internal/testlane", Outputs: []string{"record"},
		Tools: []string{"xvfb"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			if err := framework.Consume(env, consumed, "tree", product); err != nil {
				return identity.Inputs{}, err
			}
			if lane.Suite {
				digest, err := archive.Digest(testing(env))
				if err != nil {
					return identity.Inputs{}, err
				}
				consumed["swift-testing"] = digest
			}
			if dynamic {
				digest, err := archive.Digest(runtime(env))
				if err != nil {
					return identity.Inputs{}, err
				}
				consumed["swift-runtime"] = digest
			}
			args, err := arguments()
			return identity.Inputs{Arguments: args, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			chosen, found, err := testGPU("/sys/class/drm", os.Getenv(testGPUVariable))
			if err != nil {
				return nil, err
			}
			if !found {
				return nil, fmt.Errorf("%s needs a GPU's DRM render node under /dev/dri, or %s naming one", lane.Name, testGPUVariable)
			}
			if err := readWritable(chosen.renderNode); err != nil {
				return nil, err
			}
			gpu, err := winproton.GPU(chosen.renderNode)
			if err != nil {
				return nil, fmt.Errorf("%s: %w", lane.Name, err)
			}
			lease, err := winproton.Use(ctx, winproton.Store(env.Workspace), winproton.Tree, "")
			if err != nil {
				return nil, fmt.Errorf("%s: %w", lane.Name, err)
			}
			defer lease.Release()
			tree, err := env.Tree(ctx, product)
			if err != nil {
				return nil, err
			}
			if lane.Direct3D12 {
				libraries := []string{"vulkan-1.dll"}
				if slices.ContainsFunc(lane.Runs, func(run ProtonRun) bool { return run.WithoutD3D12 }) {
					libraries = append(libraries, "dxgi.dll", "d3d12.dll")
				}
				for _, dll := range libraries {
					if err := startsWithout(filepath.Join(tree, "bin", lane.Executable+".exe"), dll); err != nil {
						return nil, err
					}
				}
			}
			bwrap, err := exec.LookPath("bwrap")
			if err != nil {
				return nil, err
			}
			// Runs share the GPU, so they run one after another.
			var actions []task.Action
			var previous, names []string
			for _, run := range lane.Runs {
				// The program's directory holds what it loads beside it.
				args := append([]string{"--kill-after=10", strconv.Itoa(lane.Seconds), bwrap},
					winproton.Sandbox(lease.Path, filepath.Join(tree, "bin"))...)
				if dynamic {
					libraries, err := filepath.Glob(filepath.Join(runtime(env), "*.dll"))
					if err != nil || len(libraries) == 0 {
						return nil, fmt.Errorf("missing Windows runtime DLLs in %s", runtime(env))
					}
					if lane.Suite {
						own, err := filepath.Glob(filepath.Join(testing(env), "*.dll"))
						if err != nil || len(own) == 0 {
							return nil, fmt.Errorf("missing Swift Testing's DLLs in %s", testing(env))
						}
						libraries = append(libraries, own...)
					}
					for _, library := range libraries {
						args = append(args, "--ro-bind", library, winproton.AppMount+"/"+filepath.Base(library))
					}
				}
				env := append(winproton.Environment("-all"), chosen.deviceFilter())
				if run.WithoutD3D12 {
					env = append(env, "WINEDLLOVERRIDES=d3d12,d3d12core=")
				} else if lane.Direct3D12 {
					bindings, overrides := winproton.Direct3D12(lease.Path)
					args, env = append(args, bindings...), append(env, overrides...)
				}
				args = append(append(args, gpu...), winproton.Run(lane.Executable+".exe", true, run.Settings)...)
				name := lane.Name + "." + run.Name
				actions = append(actions, task.Action{
					Name: name, After: previous, Class: task.Test,
					Command: process.Command{
						Path: "/usr/bin/timeout", Args: append(args, run.Args...), Dir: directory,
						Env: env,
					},
				})
				previous, names = []string{name}, append(names, run.Name)
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			data, err := json.Marshal(Record{Runs: names})
			if err != nil {
				return nil, err
			}
			outputs := map[string]string{"record": filepath.Join(directory, "record.json")}
			return outputs, os.WriteFile(outputs["record"], data, 0644)
		},
	}
}

// startsWithout reports an error when Windows loads library to start
// program. A library program loads on first use is not one of them.
func startsWithout(program, library string) error {
	file, err := pe.Open(program)
	if err != nil {
		return err
	}
	defer file.Close()
	symbols, err := file.ImportedSymbols()
	if err != nil {
		return fmt.Errorf("%s: %w", program, err)
	}
	if len(symbols) == 0 {
		return fmt.Errorf("%s: no imports to read", program)
	}
	for _, symbol := range symbols {
		if name, from, _ := strings.Cut(symbol, ":"); strings.EqualFold(from, library) {
			return fmt.Errorf("%s needs %s to start: it imports %s", filepath.Base(program), library, name)
		}
	}
	return nil
}
