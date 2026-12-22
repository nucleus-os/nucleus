package androidsmoke

import (
	"bytes"
	"context"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/android"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// SDKEmulator runs the binary AAR consumer in a disposable Android guest.
func SDKEmulator() task.Task {
	return sdkLane("android-sdk-emulator", false)
}

// SDKDevice verifies the isolated APK on an explicitly selected physical phone.
func SDKDevice() task.Task {
	return sdkLane("android-sdk-device", true)
}

const probePackage = "dev.nucleus.probe"

func sdkLane(name string, physical bool) task.Task {
	t := android.ConsumerAPK("test." + name + ".linux-x86_64")
	t.Hardware = "KVM and an Android 17 x86_64 virtual device"
	t.Holds = "android-emulator"
	if physical {
		t.Holds = "android-device"
		t.Hardware = "unlocked Android 17 arm64 phone with authorized ADB, scrcpy and FFmpeg"
		t.Interrupts = "the nominated Android device's screen and input, including screen capture"
	}
	t.Recipe = identity.Module + "/internal/androidsmoke"
	build := t.Run
	t.Run = func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
		outputs, err := build(ctx, env, dir)
		if err != nil {
			return nil, err
		}
		apk := android.ConsumerAPKPath(dir)
		if physical {
			if os.Getenv("NUCLEUS_TEST_ANDROID_CAPTURE") != "1" {
				return nil, fmt.Errorf("SDK device qualification requires NUCLEUS_TEST_ANDROID_CAPTURE=1")
			}
			err = device(ctx, apk, false, probePackage, exerciseSDK)
		} else {
			err = boot(ctx, dir, apk, exerciseSDK)
		}
		if err != nil {
			return nil, err
		}
		return outputs, nil
	}
	return t
}

var surfaces = regexp.MustCompile(`surfaces (null|[1-9]\d*/[1-9]\d*) ([1-9]\d*/[1-9]\d*)`)

func exerciseSDK(ctx context.Context, g guest, apk string) (result error) {
	const pkg = probePackage
	if err := g.Install(ctx, apk, "--no-incremental", "-t"); err != nil {
		return err
	}
	defer func() {
		cleanup, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		if _, err := g.Run(cleanup, "uninstall", pkg); err != nil {
			result = fmt.Errorf("remove probe: %w (qualification: %v)", err, result)
		}
	}()
	var pid string
	launch := func() error {
		out, err := g.Launch(ctx, pkg+"/.ProbeActivity")
		if err != nil {
			return err
		}
		startup, cancel := context.WithTimeout(ctx, 30*time.Second)
		defer cancel()
		next, err := g.AwaitPID(startup, pkg)
		if err != nil || next == "" || next == pid {
			return fmt.Errorf("expected a new probe process, got %q: %v (%s) %v", next, err, out, g.failure(ctx, "probe launch"))
		}
		pid = next
		return nil
	}
	if err := launch(); err != nil {
		return err
	}
	input := func(args ...string) error {
		if !g.Focused(ctx, pkg) {
			return fmt.Errorf("probe lost focus before input")
		}
		_, err := g.Run(ctx, append([]string{"shell", "input"}, args...)...)
		return err
	}
	key := func(code string) error {
		return input("keyevent", code)
	}
	var left, right string
	var width, height int
	// Sample the live submission identities with the displayed pixels. The
	// PID filter excludes observations after a process restart.
	reports := 0
	check := func(stage string, landscape bool, wantLeft, wantRight color.RGBA) error {
		err := g.probePixels(ctx, func(frame image.Image) error {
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
				if want == copper {
					continue
				}
				// The application's own drawing, which copper covers.
				drawn := color.RGBAModel.Convert(frame.At(width*(1+2*i)/4, height*3/4)).(color.RGBA)
				if !near(drawn.R, 255) || !near(drawn.G, 127) || !near(drawn.B, 0) {
					// The probe prints each change of its views' states.
					logs, _ := g.Logs(ctx, pid, "Probe:I")
					return fmt.Errorf("GPU view %d got %v: %s", i, drawn, logs)
				}
			}
			if stage == "editor launch" {
				pixel := color.RGBAModel.Convert(frame.At(width*3/8, height/4)).(color.RGBA)
				if !near(pixel.R, 242) || !near(pixel.G, 217) || !near(pixel.B, 153) {
					return fmt.Errorf("missing bundled trail field: got %v", pixel)
				}
			}
			if err := key("F5"); err != nil {
				return err
			}
			logs, err := g.Logs(ctx, pid, "Probe:I")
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
		return input("tap", strconv.Itoa(x), strconv.Itoa(height/2))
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
	if err := check("replace", true, copper, blue); err != nil {
		return err
	}
	restart := func() error {
		if _, err := g.Run(ctx, "shell", "am", "force-stop", pkg); err != nil {
			return err
		}
		left, right, reports = "", "", 0
		return launch()
	}
	if err := restart(); err != nil {
		return err
	}
	if err := check("editor launch", false, blue, blue); err != nil {
		return err
	}
	read := func(file, want string) error {
		got, err := g.Run(ctx, "shell", "run-as", pkg, "cat", "files/"+file)
		if err != nil || got != want {
			return fmt.Errorf("%s: got %q, expected %q: %v", file, got, want, err)
		}
		return nil
	}
	if err := read("trail.txt", "Harbor Trail"); err != nil {
		return err
	}
	if err := key("F6"); err != nil {
		return err
	}
	if err := input("tap", strconv.Itoa(width/4), strconv.Itoa(height/4)); err != nil {
		return err
	}
	for i := 0; i < 30; i++ {
		logs, err := g.Logs(ctx, pid, "Probe:I")
		if err != nil {
			return err
		}
		if strings.Contains(logs, "committed") {
			break
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(150 * time.Millisecond):
		}
	}
	if err := read("note.txt", "Pier"); err != nil {
		logs, _ := g.Logs(ctx, pid, "Probe:I")
		return fmt.Errorf("%w: %s", err, logs[max(0, len(logs)-400):])
	}
	if err := restart(); err != nil {
		return err
	}
	green := color.RGBA{26, 179, 77, 255}
	return check("restored note", false, green, green)
}

func (g guest) probePixels(ctx context.Context, verify func(image.Image) error) error {
	if strings.HasPrefix(g.Serial, "emulator-") {
		return g.pixels(ctx, verify)
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	var mismatch error
	for {
		data, err := g.capture(ctx, probePackage)
		if err != nil {
			if mismatch != nil {
				return fmt.Errorf("%v: %w", mismatch, err)
			}
			return err
		}
		frame, err := png.Decode(bytes.NewReader(data))
		if err != nil {
			return err
		}
		if mismatch = verify(frame); mismatch == nil || ctx.Err() != nil {
			return mismatch
		}
	}
}

func near(a, b uint8) bool { return max(a, b)-min(a, b) <= 30 }
