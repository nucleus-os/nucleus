package androidsmoke

import (
	"context"
	"fmt"
	"image"
	"image/color"
	"regexp"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/android"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// SDKEmulator runs the binary AAR consumer in a disposable Android guest.
func SDKEmulator() task.Task {
	t := android.ConsumerAPK("test.android-sdk-emulator.linux-x86_64")
	t.Hardware = "KVM and an Android 17 x86_64 virtual device"
	t.Holds = "android-emulator"
	t.Recipe = identity.Module + "/internal/androidsmoke"
	build := t.Run
	t.Run = func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
		outputs, err := build(ctx, env, dir)
		if err != nil {
			return nil, err
		}
		if err := boot(ctx, dir, android.ConsumerAPKPath(dir), exerciseSDK); err != nil {
			return nil, err
		}
		return outputs, nil
	}
	return t
}

var surfaces = regexp.MustCompile(`surfaces (null|[1-9]\d*/[1-9]\d*) ([1-9]\d*/[1-9]\d*)`)

func exerciseSDK(ctx context.Context, g guest, apk string) error {
	const pkg = "dev.nucleus.probe"
	if _, err := g.run(ctx, "install", "--no-incremental", "-t", apk); err != nil {
		return err
	}
	if _, err := g.run(ctx, "shell", "am", "start", "-W", "-n", pkg+"/.ProbeActivity"); err != nil {
		return err
	}
	pid, err := g.run(ctx, "shell", "pidof", pkg)
	if err != nil || pid == "" {
		return g.failure(ctx, "consumer process")
	}
	key := func(code string) error {
		_, err := g.run(ctx, "shell", "input", "keyevent", code)
		return err
	}
	var left, right string
	var width, height int
	// Sample the live submission identities with the displayed pixels. The
	// PID filter excludes observations after a process restart.
	reports := 0
	check := func(stage string, landscape bool, wantLeft, wantRight color.RGBA) error {
		err := g.pixels(ctx, func(frame image.Image) error {
			width, height = frame.Bounds().Dx(), frame.Bounds().Dy()
			if (width > height) != landscape {
				return fmt.Errorf("unexpected orientation %dx%d", width, height)
			}
			for i, want := range []color.RGBA{wantLeft, wantRight} {
				if want.A == 0 {
					continue
				}
				got := color.RGBAModel.Convert(frame.At(width*(1+2*i)/4, height/2)).(color.RGBA)
				if !near(got.R, want.R) || !near(got.G, want.G) || !near(got.B, want.B) {
					return fmt.Errorf("view %d got %v want %v", i, got, want)
				}
			}
			if err := key("F5"); err != nil {
				return err
			}
			logs, err := g.run(ctx, "logcat", "-d", "--pid="+pid, "Probe:I", "*:S")
			if err != nil {
				return err
			}
			matches := surfaces.FindAllStringSubmatch(logs, -1)
			if len(matches) <= reports {
				return fmt.Errorf("missing fresh surface report: %s", logs)
			}
			reports = len(matches)
			match := matches[reports-1]
			if stage == "replace" && !strings.Contains(logs, "right retired") {
				return fmt.Errorf("right render owner did not retire")
			}
			l, r := match[1], match[2]
			id := func(value string) string { return strings.Split(value, "/")[0] }
			if id(l) == id(r) || (wantLeft.A == 0) != (l == "null") {
				return fmt.Errorf("unexpected surfaces %s %s", l, r)
			}
			if left != "" && l != "null" && id(left) != id(l) {
				return fmt.Errorf("left host changed from %s to %s", left, l)
			}
			if right != "" && (id(right) == id(r)) == (stage == "replace") {
				return fmt.Errorf("unexpected right host from %s to %s", right, r)
			}
			if stage == "restore" && l == left {
				return fmt.Errorf("left surface was not recreated")
			}
			if l != "null" {
				left = l
			}
			right = r
			return nil
		})
		if err != nil {
			return fmt.Errorf("%s: %w: %v", stage, err, g.failure(ctx, "SDK consumer "+stage))
		}
		fmt.Printf("Standalone Android %s verified\n", stage)
		return nil
	}
	if err := check("launch", false, blue, blue); err != nil {
		return err
	}
	tap := func(x int) error {
		_, err := g.run(ctx, "shell", "input", "tap", strconv.Itoa(x), strconv.Itoa(height/2))
		return err
	}
	if err := tap(width / 4); err != nil {
		return err
	}
	if err := check("input", false, copper, blue); err != nil {
		return err
	}
	for _, step := range []struct {
		key, stage string
		left       color.RGBA
	}{{"F1", "rotate", copper}, {"F2", "revoke", color.RGBA{}}, {"F3", "restore", copper}} {
		if err := key(step.key); err != nil {
			return err
		}
		if err := check(step.stage, true, step.left, blue); err != nil {
			return err
		}
	}
	if err := tap(3 * width / 4); err != nil {
		return err
	}
	if err := check("second input", true, copper, copper); err != nil {
		return err
	}
	if err := key("F4"); err != nil {
		return err
	}
	return check("replace", true, copper, blue)
}

func near(a, b uint8) bool { return max(a, b)-min(a, b) <= 30 }
