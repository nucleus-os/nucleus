// Package process runs Collider actions in owned process groups.
package process

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"sync"
	"syscall"
	"time"
)

type Command struct {
	Path        string
	Args        []string
	Dir         string
	Env         []string
	Interactive bool
	// Isolated runs the command without network access.
	Isolated bool
}

type Runner struct {
	// Escalate receives a signal when the user interrupts a second time.
	Escalate <-chan struct{}
	Silence  time.Duration
	Grace    time.Duration
}

func (runner Runner) Run(ctx context.Context, command Command, output io.Writer) (runErr error) {
	if err := ctx.Err(); err != nil {
		return err
	}
	if runner.Silence <= 0 {
		runner.Silence = time.Hour
	}
	if runner.Grace <= 0 {
		runner.Grace = 5 * time.Second
	}

	cmd := exec.Command(command.Path, command.Args...)
	if command.Isolated {
		cmd = exec.Command("bwrap", isolatedArgs(command.Path, command.Args)...)
	}
	cmd.Dir = command.Dir
	cmd.Env = append([]string{}, command.Env...)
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
