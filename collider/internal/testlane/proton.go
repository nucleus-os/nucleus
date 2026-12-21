package testlane

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/winproton"
)

// ProtonLane runs a Windows program the Linux host built under Proton, on
// the tests' GPU and an X server of the run's own, and passes when the
// program exits 0. The program judges itself: the lane reads nothing it
// prints. It needs the checkout's Proton tree and an NVIDIA GPU, so it runs
// only on a host that holds both.
type ProtonLane struct {
	Name string
	// Build is the Windows build that links Executable.
	Build      framework.Build
	Executable string
	Args       []string
	// Seconds bounds the run: a program that hangs fails the lane.
	Seconds int
}

// Task runs the program once. Its key reads the program's tree, the runner
// tree and the arguments, so it reruns when any of them changed.
func (lane ProtonLane) Task() task.Task {
	build := lane.Build
	product := build.ProductTask(lane.Executable)
	arguments := func() ([]string, error) {
		described, err := json.Marshal(struct {
			Lane, Executable, Proton string
			Args                     []string
			Seconds                  int
		}{lane.Name, lane.Executable, winproton.Tree, lane.Args, lane.Seconds})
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
			bwrap, err := exec.LookPath("bwrap")
			if err != nil {
				return nil, err
			}
			// The program's directory holds what it loads beside it.
			args := append([]string{"--kill-after=10", strconv.Itoa(lane.Seconds), bwrap},
				winproton.Sandbox(lease.Path, filepath.Join(tree, "bin"))...)
			args = append(append(append(args, gpu...), winproton.Run(lane.Executable+".exe", true)...), lane.Args...)
			command := process.Command{
				Path: "/usr/bin/timeout", Args: args, Dir: directory,
				Env: append(winproton.Environment("-all"), chosen.deviceFilter()),
			}
			if err := env.Execute(ctx, []task.Action{{Name: lane.Name + "." + lane.Executable, Class: task.Test, Command: command}}); err != nil {
				return nil, err
			}
			data, err := json.Marshal(Record{Runs: []string{lane.Executable}})
			if err != nil {
				return nil, err
			}
			outputs := map[string]string{"record": filepath.Join(directory, "record.json")}
			return outputs, os.WriteFile(outputs["record"], data, 0644)
		},
	}
}
