package androidsmoke

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/color"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/androidstandalone"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusrun"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const beaconEdits = 2
const beaconPackage = "dev.nucleus.beacon"

// CLIEmulator installs the finished Android package as a developer does,
// builds the standalone application with the CLI and runs it on a virtual
// device, through the CLI's installation policy, until it draws. It needs
// KVM, which hosted Linux runners have, and no GPU: the package qualifies
// only once it passes.
func CLIEmulator() task.Task {
	return cliLane("android-cli-emulator", false)
}

// CLIDevice checks presentation and update retention on an authorized phone.
func CLIDevice() task.Task {
	return cliLane("android-cli-device", true)
}

func cliLane(name string, physical bool) task.Task {
	t := androidstandalone.Test("test."+name+".linux-x86_64", beaconEdits)
	t.Holds = "android-emulator"
	if physical {
		t.Hardware = "unlocked Android 17 arm64 phone with authorized ADB"
		t.Holds = "android-device"
		t.Interrupts = "the nominated Android device's screen"
	}
	t.Recipe = identity.Module + "/internal/androidsmoke"
	build := t.Run
	t.Run = func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
		outputs, err := build(ctx, env, dir)
		if err != nil {
			return nil, err
		}
		apk := androidstandalone.APK(dir, 0)
		if physical {
			err = device(ctx, apk, false, beaconPackage, exerciseCLI)
		} else {
			err = boot(ctx, dir, apk, exerciseCLI)
		}
		return outputs, err
	}
	return t
}

func exerciseCLI(ctx context.Context, g guest, apk string) (result error) {
	const pkg = beaconPackage
	emulator := strings.HasPrefix(g.Serial, "emulator-")
	dir := filepath.Dir(apk)
	list := exec.CommandContext(ctx, filepath.Join(dir, "nucleus"), "devices", "--json")
	list.Env = g.Env
	out, err := list.Output()
	if err != nil {
		return fmt.Errorf("list guest: %w", err)
	}
	var devices []struct {
		Serial   string
		Eligible bool
	}
	if err := json.Unmarshal(out, &devices); err != nil {
		return err
	}
	found := false
	for _, d := range devices {
		if d.Serial == g.Serial && d.Eligible {
			found = true
		}
	}
	if !found {
		return fmt.Errorf("CLI did not identify %s as eligible", g.Serial)
	}
	var previous nucleusrun.Launch
	for revision := 0; revision <= beaconEdits; revision++ {
		path := androidstandalone.APK(dir, revision)
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		app := nucleusbuild.Result{APK: path, ApplicationID: pkg, SHA256: fmt.Sprintf("%x", sha256.Sum256(data))}
		capture := ""
		if emulator {
			capture = path + ".png"
		}
		launch, err := nucleusrun.Start(ctx, g.Device, app, capture)
		if !emulator && revision == 0 {
			// The device lane rejects preexisting packages. Only remove the
			// freshly installed fixture after checking CLI ownership.
			defer func() {
				cleanup, cancel := context.WithTimeout(context.Background(), 20*time.Second)
				defer cancel()
				if check := nucleusrun.CheckOwnership(cleanup, g.Device, pkg); check != nil {
					result = errors.Join(result, fmt.Errorf("cannot confirm Beacon ownership for cleanup: %w", check))
					return
				}
				_, remove := g.Run(cleanup, "uninstall", pkg)
				result = errors.Join(result, remove)
			}()
		}
		if err != nil {
			if emulator {
				diagnose, cancel := context.WithTimeout(ctx, 10*time.Second)
				defer cancel()
				exit, queryErr := g.Run(diagnose, "shell", "dumpsys", "activity", "exit-info", pkg)
				if queryErr != nil {
					exit = queryErr.Error()
				}
				err = errors.Join(err, fmt.Errorf("Beacon exit history: %s", exit[:min(len(exit), 4096)]), g.failure(diagnose, "Beacon presentation"))
			}
			return fmt.Errorf("revision %d: %w", revision, err)
		}
		if launch.PID == previous.PID || launch.SHA256 == previous.SHA256 {
			return fmt.Errorf("expected new Beacon process and APK at revision %d", revision)
		}
		if err := g.pixels(ctx, func(frame image.Image) error {
			center := frame.Bounds().Size().Div(2)
			got := color.RGBAModel.Convert(frame.At(center.X, center.Y)).(color.RGBA)
			if !near(got.R, 26) || !near(got.G, 77) || !near(got.B, 179) {
				return fmt.Errorf("expected Beacon blue, got %v", got)
			}
			return nil
		}); err != nil {
			return err
		}
		previous = launch
		if revision == 0 {
			_, err = g.Run(ctx, "shell", "run-as", pkg, "touch", "files/retained")
		} else {
			_, err = g.Run(ctx, "shell", "run-as", pkg, "test", "-f", "files/retained")
		}
		if err != nil {
			return err
		}
	}
	return nil
}
