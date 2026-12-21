package androidsmoke

import (
	"context"
	"fmt"
	"regexp"
	"strings"
	"time"
)

const app = "dev.nucleus.android.smoke"

func exercise(ctx context.Context, g guest, apk string) error {
	if _, err := g.run(ctx, "install", "-t", apk); err != nil {
		return err
	}
	defer func() {
		cleanup, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		g.run(cleanup, "uninstall", app)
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
		if err := g.await(ctx, pid, "periodic .*posted=[1-9]"); err != nil {
			return err
		}
		if _, err := g.run(ctx, "shell", "input", "tap", "240", "420"); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "touches=[1-9]"); err != nil {
			return err
		}
		if _, err := g.run(ctx, "shell", "input", "keyevent", "HOME"); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "pause-after-stop .*runtime\\{attached=false"); err != nil {
			return err
		}
		if _, err := g.run(ctx, launch...); err != nil {
			return err
		}
		if err := g.await(ctx, pid, "periodic .*starts=2,.*posted=[2-9][0-9]*,"); err != nil {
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
	logs, _ := g.run(ctx, "logcat", "-d", "-t", "3000", "NucleusSmoke:I", "AndroidRuntime:E", "DEBUG:E", "libc:F", "*:S")
	return fmt.Errorf("missing %s: %s", want, strings.TrimSpace(logs[max(0, len(logs)-6000):]))
}
