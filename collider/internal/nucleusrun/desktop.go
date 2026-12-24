package nucleusrun

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"time"

	"golang.org/x/mod/semver"

	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
	"github.com/nucleus-os/nucleus/collider/internal/winproton"
)

// DesktopResult reports the checked application and optional PNG.
type DesktopResult struct {
	nucleusbuild.Desktop
	Presented bool   `json:"presented,omitempty"`
	Capture   string `json:"capture,omitempty"`
}

// Format 1 candidates include desktop receipts and graphics selection.
var candidateSDK = regexp.MustCompile("^candidate-[0-9a-f]{64}$")

// Desktop runs the built product, keeping its output separate from JSON.
// A checked launch owns the child until it reports or fails.
func Desktop(ctx context.Context, project string, app nucleusbuild.Desktop, check bool, capture string, machine bool, graphics string) (DesktopResult, error) {
	result := DesktopResult{Desktop: app, Capture: capture}
	legacy := !candidateSDK.MatchString(app.SDK) && semver.Compare("v"+app.SDK, "v0.0.4") <= 0
	if graphics != "" && legacy {
		return result, fmt.Errorf("SDK %s predates Windows graphics selection by the CLI", app.SDK)
	}
	if check && legacy {
		return result, fmt.Errorf("SDK %s predates desktop presentation reporting, update the project SDK or run without --check", app.SDK)
	}
	if app.Platform == "linux" && os.Getenv("WAYLAND_SOCKET") == "" && os.Getenv("WAYLAND_DISPLAY") == "" && os.Getenv("XDG_RUNTIME_DIR") == "" {
		return result, errors.New("no Wayland display, start the app in a Wayland session")
	}
	executable, cleanup, err := prepareDesktop(ctx, app)
	if err != nil {
		return result, err
	}
	defer cleanup()
	cmd := exec.CommandContext(ctx, executable)
	var program string
	if app.Platform == "windows" && nucleusbuild.NativePlatform() == "linux" {
		cmd, err = protonCommand(ctx, executable, check)
		if err != nil {
			return result, err
		}
		program = filepath.Base(executable)
	}
	if graphics != "" {
		cmd.Env = append(cmd.Environ(), "NUCLEUS_WINDOWS_GRAPHICS="+graphics)
	}
	cmd.Dir = project
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	if machine {
		cmd.Stdout = os.Stderr
	}
	if !check {
		if program != "" {
			cmd.Args = append(cmd.Args, winproton.Run(program, false, nil)...)
		}
		return result, cmd.Run()
	}
	err = checkDesktop(ctx, cmd, capture, program)
	result.Presented = err == nil
	return result, err
}

func checkDesktop(ctx context.Context, cmd *exec.Cmd, capture, program string) error {
	dir, err := os.MkdirTemp("", "nucleus-launch-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	request := "0"
	if capture != "" {
		request = "1"
	}
	childDir := dir
	if program != "" {
		cmd.Args = append(cmd.Args, "--bind", dir, "/tmp/launch")
		cmd.Args = append(cmd.Args, winproton.Run(program, true, nil)...)
		childDir = `Z:\tmp\launch`
	}
	cmd.Env = append(cmd.Environ(), "NUCLEUS_LAUNCH_DIRECTORY="+childDir, "NUCLEUS_LAUNCH_CAPTURE="+request)
	if err := cmd.Start(); err != nil {
		return err
	}
	done := make(chan struct{})
	var waitErr error
	go func() {
		waitErr = cmd.Wait()
		close(done)
	}()
	defer func() {
		_ = cmd.Process.Kill()
		<-done
	}()
	deadline := time.NewTimer(time.Minute)
	defer deadline.Stop()
	ticker := time.NewTicker(25 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-ticker.C:
			if ready, err := desktopFrame(dir, capture); ready || err != nil {
				return err
			}
		case <-done:
			if ready, reportErr := desktopFrame(dir, capture); ready || reportErr != nil {
				return reportErr
			}
			if waitErr != nil {
				return fmt.Errorf("application failed before its first frame: %w", waitErr)
			}
			return errors.New("application exited before reporting presentation")
		case <-ctx.Done():
			return ctx.Err()
		case <-deadline.C:
			return errors.New("no first-frame report, check the display, graphics driver and SDK host diagnostics")
		}
	}
}
