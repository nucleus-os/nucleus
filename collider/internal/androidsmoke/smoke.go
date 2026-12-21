package androidsmoke

import (
	"bytes"
	"context"
	"fmt"
	"image/png"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const app = "dev.nucleus.android.smoke"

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
		if _, err := g.run(ctx, launch...); err != nil {
			return err
		}
		pid, _ := g.run(ctx, "shell", "pidof", app)
		if pid == "" {
			return g.failure(ctx, "application exited at launch")
		}
		if err := g.await(ctx, pid, "periodic .*matched=true,posted=[1-9][0-9]*,failures=1,"); err != nil {
			return err
		}
		if err := g.reference(ctx); err != nil {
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
		if _, err := g.run(ctx, "shell", "input", "keyevent", "HOME"); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "pause-after-stop .*runtime\\{attached=false"); err != nil {
			return err
		}
		before, err := g.posts(ctx, pid, "pause-after-stop")
		if err != nil {
			return err
		}
		if _, err := g.run(ctx, launch...); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "periodic .*starts=2,.*matched=true,posted=[1-9][0-9]*,failures=1,"); err != nil {
			return err
		}
		after, err := g.posts(ctx, pid, "periodic .*starts=2,")
		if err != nil {
			return err
		}
		if after <= before {
			return g.failure(ctx, "fresh post after resume")
		}
		if err := g.reference(ctx); err != nil {
			return err
		}
		if _, err := g.run(ctx, append(launch, "--activity-single-top", "--ez", "replace", "true")...); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "periodic replacements=1 .*matched=true,posted=[1-9][0-9]*,failures=1,"); err != nil {
			return err
		}
		if err := g.reference(ctx); err != nil {
			return err
		}
		if _, err := g.run(ctx, "shell", "am", "force-stop", app); err != nil {
			return err
		}
	}
	return nil
}

func (g guest) await(ctx context.Context, pid, pattern string) error {
	re := regexp.MustCompile(pattern)
	until := time.Now().Add(30 * time.Second)
	for time.Now().Before(until) {
		logs, err := g.run(ctx, "logcat", "-d", "--pid="+pid, "NucleusSmoke:I", "*:S")
		if err != nil {
			return err
		}
		if re.MatchString(logs) {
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
	return g.failure(ctx, pattern)
}

func (g guest) failure(ctx context.Context, want string) error {
	if !strings.HasPrefix(g.serial, "emulator-") {
		return fmt.Errorf("missing %s on physical device", want)
	}
	logs, _ := g.run(ctx, "logcat", "-d", "-t", "3000", "NucleusSmoke:I", "AndroidRuntime:E", "DEBUG:E", "libc:F", "*:S")
	return fmt.Errorf("missing %s: %s", want, strings.TrimSpace(logs[max(0, len(logs)-6000):]))
}

func (g guest) posts(ctx context.Context, pid, marker string) (int, error) {
	logs, err := g.run(ctx, "logcat", "-d", "--pid="+pid, "NucleusSmoke:I", "*:S")
	if err != nil {
		return 0, err
	}
	matches := regexp.MustCompile(marker+".*posted=([0-9]+)").FindAllStringSubmatch(logs, -1)
	if len(matches) == 0 {
		return 0, g.failure(ctx, marker)
	}
	return strconv.Atoi(matches[len(matches)-1][1])
}

func (g guest) reference(ctx context.Context) error {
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
		r, green, b, a := frame.At(frame.Bounds().Dx()/2, frame.Bounds().Dy()/2).RGBA()
		if r == 0 && green == 65535 && b == 0 && a == 65535 {
			return nil
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("expected opaque green center, got %d %d %d %d", r, green, b, a)
		case <-time.After(300 * time.Millisecond):
		}
	}
}
