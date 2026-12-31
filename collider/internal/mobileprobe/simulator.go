package mobileprobe

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Simulator uses a disposable tablet. Never select a user's booted simulator.
func Simulator(app string) task.Task {
	return task.Task{Name: "test.ios-simulator.macos-arm64", Role: role.MacOS, Target: macroot.Simulator.Name, Recipe: recipe, Tools: []string{"xcode"}, Needs: []string{app}, Outputs: []string{"report"}, Hardware: "iOS Simulator", Holds: "ios-simulator", Measures: true,
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(app, "tree")
			return identity.Inputs{Consumed: map[string]string{app + ".tree": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (outputs map[string]string, err error) {
			tree, err := env.Tree(ctx, app)
			if err != nil {
				return nil, err
			}
			x, err := macroot.Role(env.Baseline.MacOS.Xcode)
			if err != nil {
				return nil, err
			}
			tool, err := x.Tool("simctl")
			if err != nil {
				return nil, err
			}
			run := func(ctx context.Context, args ...string) (string, error) {
				command := exec.CommandContext(ctx, tool, args...)
				command.Env = append(os.Environ(), "DEVELOPER_DIR="+x.Developer)
				data, err := command.Output()
				if err != nil {
					var exit *exec.ExitError
					if errors.As(err, &exit) {
						data = append(data, exit.Stderr...)
					}
					return "", fmt.Errorf("simctl %s: %w: %s", args[0], err, data)
				}
				return strings.TrimSpace(string(data)), nil
			}
			ctx, cancel := context.WithTimeout(ctx, 3*time.Minute)
			defer cancel()
			id, err := run(ctx, "create", "Nucleus MobileProbe", "com.apple.CoreSimulator.SimDeviceType.iPad-mini-A17-Pro", "com.apple.CoreSimulator.SimRuntime.iOS-27-0")
			if err != nil {
				return nil, err
			}
			defer func() {
				cleanup, stop := context.WithTimeout(context.Background(), 45*time.Second)
				defer stop()
				_, _ = run(cleanup, "shutdown", id)
				_, remove := run(cleanup, "delete", id)
				err = errors.Join(err, remove)
			}()
			if _, err = run(ctx, "bootstatus", id, "-b"); err != nil {
				return nil, err
			}
			if _, err = run(ctx, "install", id, filepath.Join(tree, executable+".app")); err != nil {
				return nil, err
			}
			result, err := run(ctx, "launch", "--console", id, identifier)
			if err != nil {
				return nil, err
			}
			fmt.Fprintln(env.Log, result)
			if !strings.Contains(result, "MobileProbe passed recorded=2 presentation=unmeasured") {
				return nil, fmt.Errorf("missing successful scene recording")
			}
			file := filepath.Join(dir, "report")
			return map[string]string{"report": file}, os.WriteFile(file, []byte(result), 0644)
		}}
}
