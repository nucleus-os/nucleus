package androidsmoke

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"image/color"
	"image/png"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const app = "dev.nucleus.android.smoke"

var (
	initialScene  = color.RGBA{G: 255, A: 255}
	selectedScene = color.RGBA{B: 255, A: 255}
)

func exercise(ctx context.Context, g guest, apk string) (result error) {
	if _, err := g.run(ctx, "install", "--no-incremental", "-t", apk); err != nil {
		return err
	}
	defer func() {
		cleanup, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		if _, err := g.run(cleanup, "uninstall", app); err != nil && result == nil {
			result = err
		}
	}()
	launch := []string{"shell", "am", "start", "-W", "-n", app + "/.SmokeActivity"}
	for pass := 0; pass < 2; pass++ {
		start, err := g.run(ctx, launch...)
		if err != nil {
			return err
		}
		pid, err := g.awaitPID(ctx)
		if err != nil {
			return g.failure(ctx, fmt.Sprintf("application PID on launch %d (%s, pidof: %v)", pass+1, start, err))
		}
		if err := g.await(ctx, pid, "periodic .*keys=4,.*matched=true,posted=[1-9][0-9]*,failures=1,"); err != nil {
			return err
		}
		if err := g.reference(ctx, initialScene); err != nil {
			return err
		}
		window, err := g.run(ctx, "shell", "dumpsys", "window")
		if err != nil || !regexp.MustCompile("mCurrentFocus=.*dev\\.nucleus\\.android\\.smoke/").MatchString(window) {
			return fmt.Errorf("test activity does not have input focus")
		}
		if _, err := g.run(ctx, "shell", "input", "tap", "240", "420"); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "touch .*touches=[1-9]"); err != nil {
			return err
		}
		if err := g.reference(ctx, selectedScene); err != nil {
			return err
		}
		if _, err := g.run(ctx, "shell", "input", "keyevent", "HOME"); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "touch .*touches=[1-9](?s:.*?)pause-after-stop .*runtime\\{attached=false"); err != nil {
			return err
		}
		if _, err := g.run(ctx, launch...); err != nil {
			return err
		}
		if err := g.awaitLog(ctx, pid, "fresh post after resume", resumed); err != nil {
			return err
		}
		if err := g.reference(ctx, selectedScene); err != nil {
			return err
		}
		if _, err := g.run(ctx, append(launch, "--activity-single-top", "--ez", "replace", "true")...); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "periodic replacements=1 .*keys=4,.*matched=true,posted=[1-9][0-9]*,failures=1,"); err != nil {
			return err
		}
		if err := g.reference(ctx, initialScene); err != nil {
			return err
		}
		if _, err := g.run(ctx, "shell", "am", "force-stop", app); err != nil {
			return err
		}
	}
	return nil
}

// A cold guest can report a successful am start -W before pidof sees
// the process. Wait for that launch only. Once observed, the same PID
// must serve every check until the explicit force-stop.
func (g guest) awaitPID(ctx context.Context) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	for {
		pid, err := g.run(ctx, "shell", "pidof", app)
		if err == nil && pid != "" {
			return pid, nil
		}
		var exit *exec.ExitError
		if err != nil && (!errors.As(err, &exit) || exit.ExitCode() != 1) {
			return "", err
		}
		select {
		case <-ctx.Done():
			return "", ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
	}
}

func (g guest) await(ctx context.Context, pid, pattern string) error {
	return g.awaitLog(ctx, pid, pattern, regexp.MustCompile(pattern).MatchString)
}

func (g guest) awaitLog(ctx context.Context, pid, want string, ready func(string) bool) error {
	until := time.Now().Add(30 * time.Second)
	for time.Now().Before(until) {
		logs, err := g.run(ctx, "logcat", "-d", "--pid="+pid, "NucleusSmoke:I", "*:S")
		if err != nil {
			return err
		}
		if ready(logs) {
			return nil
		}
		if active, _ := g.run(ctx, "shell", "pidof", app); active != pid {
			break
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(300 * time.Millisecond):
		}
	}
	return g.failure(ctx, want)
}

func (g guest) failure(ctx context.Context, want string) error {
	if !strings.HasPrefix(g.serial, "emulator-") {
		return fmt.Errorf("missing %s on physical device", want)
	}
	logs, _ := g.run(ctx, "logcat", "-d", "-t", "3000", "NucleusSmoke:I", "AndroidRuntime:E", "DEBUG:E", "libc:F", "*:S")
	return fmt.Errorf("missing %s: %s", want, strings.TrimSpace(logs[max(0, len(logs)-6000):]))
}

// Android can restart the activity before the first touch. Anchor recovery
// to the actual pause and require a later post on that same view.
func resumed(logs string) bool {
	pause := strings.LastIndex(logs, "pause-after-stop replacements=0 ")
	if pause < 0 {
		return false
	}
	line, later, _ := strings.Cut(logs[pause:], "\n")
	count := regexp.MustCompile(`posted=([0-9]+),`).FindStringSubmatch(line)
	if count == nil {
		return false
	}
	before, err := strconv.Atoi(count[1])
	if err != nil {
		return false
	}
	post := regexp.MustCompile(`periodic replacements=0 .*matched=true,posted=([0-9]+),failures=1,`)
	for _, match := range post.FindAllStringSubmatch(later, -1) {
		if after, err := strconv.Atoi(match[1]); err == nil && after > before {
			return true
		}
	}
	return false
}

func (g guest) reference(ctx context.Context, want color.RGBA) error {
	if !strings.HasPrefix(g.serial, "emulator-") {
		return nil // Never capture a physical device's screen.
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	for {
		c := exec.CommandContext(ctx, g.adb, "-s", g.serial, "exec-out", "screencap", "-p")
		c.Env = g.env
		data, err := c.Output()
		if err != nil {
			return err
		}
		frame, err := png.Decode(bytes.NewReader(data))
		if err != nil {
			return err
		}
		got := color.RGBAModel.Convert(frame.At(frame.Bounds().Dx()/2, frame.Bounds().Dy()/2))
		if got == want {
			return nil
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("expected center pixel %v, got %v", want, got)
		case <-time.After(300 * time.Millisecond):
		}
	}
}
