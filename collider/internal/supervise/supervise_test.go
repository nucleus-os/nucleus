package supervise

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
)

// child is this test program as the command a runner supervises.
func child(behavior ...string) process.Command {
	return process.Command{Path: os.Args[0], Env: append(os.Environ(), "SUPERVISE_TEST_CHILD="+strings.Join(behavior, " "))}
}

func TestMain(m *testing.M) {
	behavior, argument, _ := strings.Cut(os.Getenv("SUPERVISE_TEST_CHILD"), " ")
	switch behavior {
	case "":
		os.Exit(m.Run())
	case "exit":
		status, err := strconv.Atoi(argument)
		if err != nil {
			panic(err)
		}
		os.Exit(status)
	case "spin":
		// It works for a while and ends.
		for end := time.Now().Add(200 * time.Millisecond); time.Now().Before(end); {
		}
		os.Exit(0)
	case "report":
		// It says what a process it started and waited for used.
		worker := exec.Command(os.Args[0])
		worker.Env = append(os.Environ(), "SUPERVISE_TEST_CHILD=spin")
		if err := worker.Run(); err != nil {
			panic(err)
		}
		fmt.Print(int64(worker.ProcessState.UserTime() + worker.ProcessState.SystemTime()))
		os.Exit(0)
	case "stubborn":
		// It refuses to end when asked and leaves a process that keeps its
		// output open, so a runner returns only once both are gone.
		signal.Ignore(os.Interrupt, syscall.SIGTERM)
		sleeper := exec.Command(os.Args[0])
		sleeper.Env = append(os.Environ(), "SUPERVISE_TEST_CHILD=sleep")
		sleeper.Stdout = os.Stdout
		if err := sleeper.Start(); err != nil {
			panic(err)
		}
		os.Stdout.WriteString("ready")
	}
	time.Sleep(time.Minute)
	os.Exit(0)
}

// accounted runs command, whose child reports what a process of its own
// used, and requires the runner's account to hold at least that.
func accounted(t *testing.T, command process.Command) {
	t.Helper()
	var output bytes.Buffer
	usage, err := Runner{}.Run(t.Context(), command, &output)
	if err != nil {
		t.Fatalf("%v\n%s", err, output.String())
	}
	reported, err := strconv.ParseInt(output.String(), 10, 64)
	if err != nil {
		t.Fatal(err)
	}
	if reported == 0 || usage.User+usage.System < time.Duration(reported) {
		t.Errorf("the runner counted %s of processor time, a process of the command alone used %s", usage.User+usage.System, time.Duration(reported))
	}
	if usage.MaxResidentKB == 0 {
		t.Error("the runner counted no memory")
	}
}

func TestUsageCountsWhatTheCommandStarted(t *testing.T) { accounted(t, child("report")) }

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
		_, err := runner.Run(ctx, child("stubborn"), output)
		done <- err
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
	_, err := runner.Run(context.Background(), child("sleep"), io.Discard)
	if err == nil || !strings.Contains(err.Error(), "command silent") {
		t.Fatalf("expected silence timeout, got %v", err)
	}
}

// An exit status the command names as success succeeds; any other nonzero
// status still fails.
func TestNamedExitStatusesSucceed(t *testing.T) {
	exit := func(status string, succeeds []int) error {
		command := child("exit", status)
		command.Succeeds = succeeds
		_, err := Runner{}.Run(context.Background(), command, io.Discard)
		return err
	}
	if err := exit("69", []int{69}); err != nil {
		t.Fatalf("a named status failed: %v", err)
	}
	if err := exit("1", []int{69}); err == nil {
		t.Fatal("an unnamed status succeeded")
	}
	if err := exit("69", nil); err == nil {
		t.Fatal("a status succeeded without being named")
	}
}
