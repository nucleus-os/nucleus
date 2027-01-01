package mobileprobe

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Simulators share one binary and use only disposable sessions. Keep the
// mini as the focused control. Tablets also exercise multiwindow launch.
func Simulators(app string) []task.Task {
	return []task.Task{
		simulator(app, "", "iPad-mini-A17-Pro"),
		simulator(app, ".ipad11", "iPad-Pro-11-inch-M5-12GB"),
		simulator(app, ".ipad13", "iPad-Pro-13-inch-M5-12GB"),
		simulator(app, ".compact", "iPhone-SE-3rd-generation"),
		simulator(app, ".large", "iPhone-14-Pro-Max"),
	}
}

func simulator(app, suffix, model string) task.Task {
	return task.Task{Name: "test.ios-simulator" + suffix + ".macos-arm64", Role: role.MacOS, Target: macroot.Simulator.Name, Recipe: recipe, Tools: []string{"xcode"}, Needs: []string{app}, Outputs: []string{"report"}, Hardware: "iOS Simulator", Holds: "ios-simulator", Measures: true,
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(app, "tree")
			return identity.Inputs{Arguments: []string{model}, Consumed: map[string]string{app + ".tree": digest}}, err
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
			return runSimulator(ctx, x, model, macroot.MobileMinimum, tree, dir, env.Log, false)
		}}
}

// CheckClient exercises the packaged app on a disposable tablet. The
// Simulator does not present Metal frames, so only require scene layout.
func CheckClient(ctx context.Context, tree, dir string, log io.Writer) error {
	developer, err := macroot.Selection()
	if err != nil {
		return err
	}
	x, err := macroot.At(developer)
	if err != nil {
		return err
	}
	check := func(version string) error {
		fmt.Fprintln(log, "Checking SDK client on iOS Simulator", version)
		_, err := runSimulator(ctx, x, "iPad-mini-A17-Pro", version, tree, dir, log, true)
		return err
	}
	if err := check(macroot.MobileMinimum); err != nil {
		return err
	}
	current, err := macroot.SDKVersion(macroot.Simulator.Sysroot(x))
	if err != nil || current == macroot.MobileMinimum {
		return err
	}
	tool, err := x.Tool("simctl")
	if err != nil {
		return err
	}
	cmd := exec.CommandContext(ctx, tool, "list", "runtimes", "-j")
	cmd.Env = append(os.Environ(), "DEVELOPER_DIR="+x.Developer)
	data, err := cmd.Output()
	if err != nil {
		return err
	}
	var list struct {
		Runtimes []struct {
			Identifier  string
			IsAvailable bool
		}
	}
	if err := json.Unmarshal(data, &list); err != nil {
		return err
	}
	for _, runtime := range list.Runtimes {
		if runtime.IsAvailable && runtime.Identifier == runtimeID(current) {
			return check(current)
		}
	}
	fmt.Fprintf(log, "iOS %s Simulator unavailable, SDK client unmeasured on that runtime\n", current)
	return nil
}

func runtimeID(version string) string {
	return "com.apple.CoreSimulator.SimRuntime.iOS-" + strings.ReplaceAll(version, ".", "-")
}

func runSimulator(ctx context.Context, x macroot.Xcode, model, version, tree, dir string, log io.Writer, client bool) (outputs map[string]string, err error) {
	tool, err := x.Tool("simctl")
	if err != nil {
		return nil, err
	}
	simctl := func(ctx context.Context, args ...string) *exec.Cmd {
		command := exec.CommandContext(ctx, tool, args...)
		command.Env = append(os.Environ(), "DEVELOPER_DIR="+x.Developer)
		return command
	}
	run := func(ctx context.Context, args ...string) (string, error) {
		command := simctl(ctx, args...)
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
	id, err := run(ctx, "create", "Bitmeadow MobileProbe", "com.apple.CoreSimulator.SimDeviceType."+model, runtimeID(version))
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
	if client {
		result, err := run(ctx, "launch", "--console", id, identifier, "--check-sdk")
		if err != nil {
			return nil, err
		}
		fmt.Fprintln(log, result)
		if !strings.Contains("\n"+result+"\n", "\nSDK client passed layout on "+version+"\n") {
			return nil, fmt.Errorf("missing SDK client layout on iOS %s", version)
		}
		return nil, nil
	}
	// Keep the original console attached across both real UIKit
	// transitions. A fresh process cannot satisfy this handshake.
	launch := simctl(ctx, "launch", "--console", id, identifier)
	launch.Stderr = log
	console, err := launch.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err := launch.Start(); err != nil {
		return nil, err
	}
	var report strings.Builder
	lines := bufio.NewScanner(console)
	for lines.Scan() {
		line := lines.Text()
		fmt.Fprintln(log, line)
		fmt.Fprintln(&report, line)
		switch line {
		case "MobileProbe active":
			_, err = run(ctx, "launch", id, "com.apple.Preferences")
		case "MobileProbe background":
			_, err = run(ctx, "launch", id, identifier)
		}
		if err != nil {
			cancel()
			break
		}
	}
	if lines.Err() != nil {
		cancel()
	}
	if err := errors.Join(err, lines.Err(), launch.Wait()); err != nil {
		return nil, err
	}
	result := report.String()
	if !strings.Contains(result, "MobileProbe passed recorded=2 resumed=1 presentation=unmeasured") {
		return nil, fmt.Errorf("missing successful scene resume")
	}
	var phases []string
	if !strings.HasPrefix(model, "iPhone") {
		phases = append(phases, "sessions", "restore")
	}
	phases = append(phases, "interaction")
	for _, phase := range phases {
		output, err := run(ctx, "launch", "--console", id, identifier, "--"+phase)
		if err != nil {
			return nil, err
		}
		fmt.Fprintln(log, output)
		if !strings.Contains(output, "MobileProbe passed "+phase) {
			return nil, fmt.Errorf("missing successful %s check: %s", phase, output)
		}
		result += "\n" + output
	}
	file := filepath.Join(dir, "report")
	return map[string]string{"report": file}, os.WriteFile(file, []byte(result), 0644)
}
