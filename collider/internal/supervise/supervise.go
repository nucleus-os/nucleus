// Package supervise runs commands in owned process groups: it bounds silence,
// forwards cancellation to the whole group, and hands interactive commands the
// terminal.
package supervise

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"runtime"
	"slices"
	"sync"
	"syscall"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/process"
)

type Runner struct {
	// Escalate receives a signal when the user interrupts a second time.
	Escalate <-chan struct{}
	Silence  time.Duration
	Grace    time.Duration
}

// Usage is the processor time and peak memory of a command's processes that
// the command waited for. A delegated command runs in a service, which
// reports none of its own.
type Usage struct {
	User, System time.Duration
	// MaxResidentKB is the largest resident set of any one process.
	MaxResidentKB int64
}

// Run runs command to its end and returns what it used. A command that
// fails inside a macOS root is followed in output by what the kernel denied
// its processes: the path a build named and the root does not hold is the
// first thing to read.
func (runner Runner) Run(ctx context.Context, command process.Command, output io.Writer) (Usage, error) {
	confined := runtime.GOOS == "darwin" && command.Isolated && command.Root != nil
	if confined {
		command.Report = report()
	}
	started := time.Now()
	cmd := command.Exec()
	err := runner.run(ctx, command, cmd, output)
	if confined && err != nil && ctx.Err() == nil {
		for _, denied := range denials(ctx, command.Report, started) {
			fmt.Fprintf(output, "denied: %s\n", denied)
		}
	}
	var usage Usage
	if state := cmd.ProcessState; state != nil {
		usage.User, usage.System = state.UserTime(), state.SystemTime()
		if resources, ok := state.SysUsage().(*syscall.Rusage); ok {
			usage.MaxResidentKB = int64(resources.Maxrss)
			if runtime.GOOS == "darwin" {
				// Darwin counts bytes where Linux counts kilobytes.
				usage.MaxResidentKB /= 1024
			}
		}
	}
	return usage, err
}

func (runner Runner) run(ctx context.Context, command process.Command, cmd *exec.Cmd, output io.Writer) (runErr error) {
	if err := ctx.Err(); err != nil {
		return err
	}
	if runner.Silence <= 0 {
		runner.Silence = time.Hour
	}
	if runner.Grace <= 0 {
		runner.Grace = 5 * time.Second
	}

	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	stream := &activityWriter{output: output, last: time.Now()}
	cmd.Stdout = stream
	cmd.Stderr = stream
	cmd.WaitDelay = runner.Grace
	var terminal *os.File
	if command.Interactive {
		var err error
		terminal, err = attachTerminal(cmd)
		if err != nil {
			return err
		}
		defer terminal.Close()
		defer func() {
			runErr = errors.Join(runErr, restoreTerminal(terminal))
		}()
	}
	if err := cmd.Start(); err != nil {
		return err
	}

	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	silence := time.NewTimer(runner.Silence)
	defer silence.Stop()
	silenceDeadline := silence.C
	if terminal != nil {
		// A foreground command can legitimately wait for user input.
		silenceDeadline = nil
	}
	for {
		select {
		case err := <-done:
			if errors.Is(err, exec.ErrWaitDelay) {
				return errors.Join(err, signalGroup(cmd.Process, syscall.SIGKILL))
			}
			var exit *exec.ExitError
			if errors.As(err, &exit) && slices.Contains(command.Succeeds, exit.ExitCode()) {
				return nil
			}
			return err
		case <-ctx.Done():
			return runner.stop(cmd.Process, done, ctx.Err())
		case <-silenceDeadline:
			remaining := runner.Silence - stream.idle()
			if remaining <= 0 {
				return runner.stop(cmd.Process, done, fmt.Errorf("command silent for %s", runner.Silence))
			}
			silence.Reset(remaining)
		}
	}
}

func (runner Runner) stop(process *os.Process, done <-chan error, cause error) error {
	signalErr := signalGroup(process, syscall.SIGTERM)
	grace := time.NewTimer(runner.Grace)
	defer grace.Stop()
	select {
	case <-done:
		// The leader can exit before the other members of its process group.
		return errors.Join(cause, signalErr, signalGroup(process, syscall.SIGKILL))
	case <-runner.Escalate:
	case <-grace.C:
	}
	killErr := signalGroup(process, syscall.SIGKILL)
	<-done
	return errors.Join(cause, signalErr, killErr)
}

func signalGroup(process *os.Process, signal syscall.Signal) error {
	err := syscall.Kill(-process.Pid, signal)
	if errors.Is(err, syscall.ESRCH) {
		return nil
	}
	return err
}

type activityWriter struct {
	mu     sync.Mutex
	last   time.Time
	output io.Writer
}

func (writer *activityWriter) Write(data []byte) (int, error) {
	writer.mu.Lock()
	writer.last = time.Now()
	writer.mu.Unlock()
	return writer.output.Write(data)
}

func (writer *activityWriter) idle() time.Duration {
	writer.mu.Lock()
	defer writer.mu.Unlock()
	return time.Since(writer.last)
}
