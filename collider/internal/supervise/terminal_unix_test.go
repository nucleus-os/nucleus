//go:build unix

package supervise

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/creack/pty"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
)

func TestInteractiveCommandRestoresForeground(t *testing.T) {
	if os.Getenv("COLLIDER_TERMINAL_TEST_CHILD") == "1" {
		runTerminalTestChild(t)
		return
	}

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	child := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestInteractiveCommandRestoresForeground$")
	child.Env = append(os.Environ(), "COLLIDER_TERMINAL_TEST_CHILD=1")
	terminal, err := pty.Start(child)
	if err != nil {
		t.Fatal(err)
	}
	defer terminal.Close()

	done := make(chan error, 1)
	go func() { done <- child.Wait() }()
	lines := make(chan string, 32)
	go func() {
		defer close(lines)
		scanner := bufio.NewScanner(terminal)
		for scanner.Scan() {
			select {
			case lines <- scanner.Text():
			case <-ctx.Done():
				return
			}
		}
	}()

	var transcript []string
	for {
		select {
		case line, ok := <-lines:
			if !ok {
				select {
				case err := <-done:
					if err != nil || !strings.Contains(strings.Join(transcript, "\n"), "foreground restored") {
						t.Fatalf("terminal helper: %v\n%s", err, strings.Join(transcript, "\n"))
					}
					return
				case <-ctx.Done():
					t.Fatalf("terminal helper failed to exit: %q", transcript)
				}
			}
			transcript = append(transcript, line)
			if strings.TrimSpace(line) == "ready for input" {
				if _, err := io.WriteString(terminal, "from parent\n"); err != nil {
					t.Fatal(err)
				}
			}
		case <-ctx.Done():
			t.Fatalf("terminal handoff timed out: %q", transcript)
		}
	}
}

func runTerminalTestChild(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_, err := (Runner{}).Run(ctx, process.Command{
		Path: "/bin/sh",
		Args: []string{"-c", `
			printf 'ready for input\n'
			IFS= read -r value
			test "$value" = 'from parent'
		`},
		Interactive: true,
	}, io.Discard)
	if err != nil {
		t.Fatal(err)
	}

	terminal, err := os.Open("/dev/tty")
	if err != nil {
		t.Fatal(err)
	}
	defer terminal.Close()
	var group int32
	if err := terminalGroup(terminal, syscall.TIOCGPGRP, &group); err != nil {
		t.Fatal(err)
	}
	if group != int32(syscall.Getpgrp()) {
		t.Fatalf("foreground group = %d, want %d", group, syscall.Getpgrp())
	}
	fmt.Println("foreground restored")
}
