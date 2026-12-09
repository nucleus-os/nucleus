package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/devruntime"
	"github.com/nucleus-os/nucleus/collider/internal/tracy"
)

// profiling records one Tracy-enabled session into directory.
type profiling struct {
	directory string
	tools     string
	port      int
	seconds   int
	log       io.Writer
}

// readiness is how long the supervisor has to report the shell ready.
const readiness = 15 * time.Second

func (p profiling) run(ctx context.Context, launch devruntime.Launch, prefix string, variables []string, selection devruntime.Selection) error {
	if err := os.MkdirAll(p.directory, 0755); err != nil {
		return err
	}
	port, err := freePort(p.port)
	if err != nil {
		return err
	}
	status := filepath.Join(p.directory, "session-status")
	launch.StatusFile = status
	path, arguments, err := launch.Command(prefix)
	if err != nil {
		return err
	}
	metadata := fmt.Sprintf("created_at=%s\nselection=%s\nport=%d\nseconds=%d\nscale=%g\npresent_mode=%s\nvk_validation=%t\n",
		time.Now().UTC().Format(time.RFC3339), selection.Name(), port, p.seconds, launch.Scale, launch.PresentMode, launch.Validation)
	if err := os.WriteFile(filepath.Join(p.directory, "metadata.txt"), []byte(metadata), 0644); err != nil {
		return err
	}
	sessionLog, err := os.Create(filepath.Join(p.directory, "session.log"))
	if err != nil {
		return err
	}
	defer sessionLog.Close()
	session := exec.Command(path, arguments...)
	session.Stdout, session.Stderr = sessionLog, sessionLog
	session.Env = append(append(os.Environ(), variables...), "TRACY_PORT="+strconv.Itoa(port))
	if err := session.Start(); err != nil {
		return err
	}
	sessionDone := make(chan error, 1)
	go func() { sessionDone <- session.Wait() }()
	stop := func() {
		_ = session.Process.Signal(syscall.SIGTERM)
		<-sessionDone
	}
	if err := waitReady(ctx, status, sessionDone, sessionLog.Name()); err != nil {
		if !errors.Is(err, errSessionEnded) {
			stop()
		}
		return err
	}
	fmt.Fprintf(p.log, "profile: %s\n", p.directory)
	capturePath := filepath.Join(p.directory, "capture.tracy")
	captureArguments := []string{"-o", capturePath, "-a", "127.0.0.1", "-p", strconv.Itoa(port)}
	if p.seconds > 0 {
		captureArguments = append(captureArguments, "-s", strconv.Itoa(p.seconds))
	}
	captureLog, err := os.Create(filepath.Join(p.directory, "capture.log"))
	if err != nil {
		stop()
		return err
	}
	defer captureLog.Close()
	capture := exec.CommandContext(ctx, filepath.Join(p.tools, "bin", tracy.Capture), captureArguments...)
	capture.Stdout, capture.Stderr = captureLog, captureLog
	if err := capture.Start(); err != nil {
		stop()
		return err
	}
	captureDone := make(chan error, 1)
	go func() { captureDone <- capture.Wait() }()
	select {
	case <-captureDone:
		// The capture ended at its deadline or when the client
		// disconnected; the session ends with it.
		stop()
	case err := <-sessionDone:
		<-captureDone
		if err != nil {
			return fmt.Errorf("the session failed while profiling: %w; see %s", err, sessionLog.Name())
		}
	}
	if info, err := os.Stat(capturePath); err != nil || info.Size() == 0 {
		return fmt.Errorf("Tracy recorded nothing; see %s and %s", captureLog.Name(), sessionLog.Name())
	}
	return p.summarize(ctx, capturePath)
}

func (p profiling) summarize(ctx context.Context, capture string) error {
	export := filepath.Join(p.tools, "bin", tracy.Export)
	zones, err := exec.CommandContext(ctx, export, "-u", capture).Output()
	if err != nil {
		return fmt.Errorf("export the capture's zones: %w", err)
	}
	plots, err := exec.CommandContext(ctx, export, "-u", "-p", capture).Output()
	if err != nil {
		return fmt.Errorf("export the capture's plots: %w", err)
	}
	for name, data := range map[string][]byte{"zones.csv": zones, "plots.csv": plots} {
		if err := os.WriteFile(filepath.Join(p.directory, name), data, 0644); err != nil {
			return err
		}
	}
	summary, err := devruntime.Summarize(strings.NewReader(string(zones)), strings.NewReader(string(plots)))
	if err != nil {
		return err
	}
	if summary.Empty() {
		return fmt.Errorf("the capture holds no zones or plots: the compositor likely failed during bring-up; see %s", filepath.Join(p.directory, "session.log"))
	}
	summaryPath := filepath.Join(p.directory, "summary.txt")
	if err := os.WriteFile(summaryPath, []byte(summary.String()), 0644); err != nil {
		return err
	}
	fmt.Fprintf(p.log, "profile captured: %s\n", summaryPath)
	return nil
}

var errSessionEnded = errors.New("the session ended during bring-up")

// waitReady waits for the supervisor to report the shell ready.
func waitReady(ctx context.Context, status string, sessionDone <-chan error, log string) error {
	deadline := time.After(readiness)
	tick := time.NewTicker(100 * time.Millisecond)
	defer tick.Stop()
	for {
		if text, err := os.ReadFile(status); err == nil {
			milestone, role, reason := devruntime.SessionStatus(string(text))
			if milestone == "shellReady" && role == "shell" {
				return nil
			}
			if milestone == "failed" {
				return fmt.Errorf("the session supervisor reported a startup failure (%s); see %s", reason, log)
			}
		}
		select {
		case err := <-sessionDone:
			return fmt.Errorf("%w (%v); see %s", errSessionEnded, err, log)
		case <-deadline:
			return fmt.Errorf("the compositor and shell were not ready within %s; see %s", readiness, log)
		case <-ctx.Done():
			return ctx.Err()
		case <-tick.C:
		}
	}
}

// freePort is the first port from first on that nothing listens on.
func freePort(first int) (int, error) {
	for port := first; port <= first+32; port++ {
		listener, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port))
		if err == nil {
			listener.Close()
			return port, nil
		}
	}
	return 0, fmt.Errorf("no free Tracy port from %d to %d", first, first+32)
}
