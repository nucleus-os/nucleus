package supervise

import (
	"context"
	"errors"
	"io"
	"strings"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/process"
)

type readyWriter chan struct{}

func (writer readyWriter) Write(data []byte) (int, error) {
	select {
	case writer <- struct{}{}:
	default:
	}
	return len(data), nil
}

func TestCancellationEscalatesForTermIgnoringGroup(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	escalate := make(chan struct{})
	output := make(readyWriter, 1)
	runner := Runner{Escalate: escalate, Grace: time.Minute}
	done := make(chan error, 1)
	go func() {
		done <- runner.Run(ctx, process.Command{Path: "/bin/sh", Args: []string{
			"-c", "trap '' TERM; /bin/sleep 60 & printf ready; wait",
		}}, output)
	}()
	select {
	case <-output:
	case <-time.After(5 * time.Second):
		close(escalate)
		t.Fatal("command did not start")
	}
	cancel()
	close(escalate)
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("expected cancellation, got %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("command group did not stop")
	}
}

func TestSilentCommandStops(t *testing.T) {
	runner := Runner{Silence: 50 * time.Millisecond}
	err := runner.Run(context.Background(), process.Command{Path: "/bin/sleep", Args: []string{"30"}}, io.Discard)
	if err == nil || !strings.Contains(err.Error(), "command silent") {
		t.Fatalf("expected silence timeout, got %v", err)
	}
}
