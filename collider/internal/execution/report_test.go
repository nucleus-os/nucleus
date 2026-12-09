package execution

import (
	"bytes"
	"strings"
	"testing"
)

func write(t *testing.T, output *taskOutput, chunks ...string) {
	t.Helper()
	for _, chunk := range chunks {
		if _, err := output.Write([]byte(chunk)); err != nil {
			t.Fatal(err)
		}
	}
}

func TestActionsGroupEachActionWithItsOutputAndSuspendChildCommands(t *testing.T) {
	var log, console bytes.Buffer
	report := &Report{Output: &console, Actions: true, Secrets: []string{"private-value"}}
	if err := report.start("build", false); err != nil {
		t.Fatal(err)
	}
	output := &taskOutput{task: "build", log: &log, report: report}
	write(t, output, "private-", "value\n::error::child annotation\n::endgroup::\n")
	if console.Len() != 0 {
		t.Fatalf("output was shown before the action finished: %q", console.String())
	}
	if err := report.finish(Event{Task: "build", State: "failed", Error: "exit status 1"}); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(log.String()+console.String(), "private-value") {
		t.Fatal("secret was not scrubbed")
	}
	lines := strings.Split(strings.TrimSuffix(console.String(), "\n"), "\n")
	token := report.stopToken
	want := []string{
		lines[0],
		"::stop-commands::" + token,
		"[redacted]",
		"::error::child annotation",
		"::endgroup::",
		"::" + token + "::",
		"::endgroup::",
		"::error title=build::build: exit status 1",
	}
	if !strings.HasPrefix(lines[0], "::group::build failed in ") || token == "" || strings.Join(lines, "\n") != strings.Join(want, "\n") {
		t.Fatalf("unexpected console output:\n%s", console.String())
	}
}

func TestConsoleShowsOneLinePerActionAndTheOutputOfFailures(t *testing.T) {
	var console bytes.Buffer
	report := &Report{Output: &console}
	for _, task := range []string{"compile", "test"} {
		if err := report.start(task, false); err != nil {
			t.Fatal(err)
		}
		write(t, &taskOutput{task: task, log: &bytes.Buffer{}, report: report}, task+" output\n")
	}
	if err := report.finish(Event{Task: "compile", State: "passed"}); err != nil {
		t.Fatal(err)
	}
	if err := report.finish(Event{Task: "test", State: "failed", Error: "exit status 1"}); err != nil {
		t.Fatal(err)
	}
	if err := report.finish(Event{Task: "link", State: "blocked", BlockedBy: []string{"test"}}); err != nil {
		t.Fatal(err)
	}
	shown := console.String()
	for _, want := range []string{"compile passed in ", "test failed in ", "  test output\n  exit status 1\n", "link blocked by test\n"} {
		if !strings.Contains(shown, want) {
			t.Fatalf("console lacks %q:\n%s", want, shown)
		}
	}
	if strings.Contains(shown, "compile output") {
		t.Fatalf("a passing action's output was shown:\n%s", shown)
	}
}

func TestAForegroundActionStreamsAndOthersWaitForIt(t *testing.T) {
	var console bytes.Buffer
	report := &Report{Output: &console}
	if err := report.start("session", true); err != nil {
		t.Fatal(err)
	}
	if err := report.start("build", false); err != nil {
		t.Fatal(err)
	}
	write(t, &taskOutput{task: "session", log: &bytes.Buffer{}, report: report}, "live\n")
	if err := report.finish(Event{Task: "build", State: "passed"}); err != nil {
		t.Fatal(err)
	}
	if console.String() != "live\n" {
		t.Fatalf("console showed more than the foreground action: %q", console.String())
	}
	if err := report.finish(Event{Task: "session", State: "passed"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(console.String(), "build passed in ") || !strings.Contains(console.String(), "session passed in ") {
		t.Fatalf("deferred results were not shown: %q", console.String())
	}
}
