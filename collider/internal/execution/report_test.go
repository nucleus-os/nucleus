package execution

import (
	"bytes"
	"fmt"
	"strings"
	"testing"
	"time"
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
	if console.String() != "build started\n" {
		t.Fatalf("output was shown before the action finished: %q", console.String())
	}
	console.Reset()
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

func TestConsoleStreamsDistinctIssuesBeforeSlowWorkEnds(t *testing.T) {
	var log, console bytes.Buffer
	report := &Report{Output: &console}
	for _, name := range []string{"slow", "compile"} {
		if err := report.start(name, false); err != nil {
			t.Fatal(err)
		}
	}
	output := &taskOutput{task: "compile", log: &log, report: report}
	message := "View.swift:12:7: error: missing name\n"
	issue := "✘ Test draw(seed:) recorded an issue with 1 argument seed → "
	write(t, output, message[:6], message[6:], message, issue+"1\n", issue+"2\n")
	if strings.Count(console.String(), message) != 1 || strings.Count(console.String(), issue) != 2 ||
		strings.Count(log.String(), message) != 2 {
		t.Fatalf("live diagnostics %q, log %q", console.String(), log.String())
	}
	write(t, output, strings.Repeat("noise\n", 100))
	if err := report.finish(Event{Task: "compile", State: "failed"}); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(console.String(), "noise") || strings.Count(log.String(), "noise") != 100 {
		t.Fatalf("unexpected tail %q", console.String())
	}
}

func TestSwiftTestingReportsArgumentStartsAndOneFunctionEnd(t *testing.T) {
	for _, row := range [][3]string{
		{"◇ Test run started.", "", "runner-start"},
		{"✔ Test run with 1 test passed after 1 second.", "", "runner-end"},
		{"[bitmeadow][info][vulkan-device] selected GPU", "", "device"},
		{"[bitmeadow][info][renderer] pipeline warm-up compiled 241 pipelines in 100 ms", "", "warmup"},
		{"◇ Test draw(seed:) started.", "draw(seed:)", "start"},
		{"◇ Test case passing 1 argument seed → 2 to draw(seed:) started.", "case passing 1 argument seed → 2 to draw(seed:)", "case"},
		{"◇ Test case passing 1 argument seed → 2 to draw(seed:) started (repetition 2).", "case passing 1 argument seed → 2 to draw(seed:) (repetition 2).", "repeat"},
		{"◇ Test draw(seed:) started (repetition 2).", "draw(seed:) (repetition 2).", "repeat"},
		{"✔ Test draw(seed:) with 2 test cases passed after 1 second.", "draw(seed:)", "end"},
		{"✘ Test draw() failed after 2 seconds with 1 issue.", "draw()", "end"},
	} {
		if name, state := testEvent(row[0]); name != row[1] || state != row[2] {
			t.Fatalf("%q gave %q %q", row[0], name, state)
		}
	}
}

func TestCrashAndCancellationKeepTheirOutcomes(t *testing.T) {
	var log, console bytes.Buffer
	report := &Report{Output: &console}
	for _, task := range []string{"crash", "interrupted"} {
		if err := report.start(task, false); err != nil {
			t.Fatal(err)
		}
	}
	write(t, &taskOutput{task: "crash", log: &log, report: report}, "*** Signal 6: aborted\nbacktrace\n")
	if !strings.Contains(console.String(), "*** Signal 6") || !strings.Contains(log.String(), "backtrace") {
		t.Fatalf("console %q, log %q", &console, &log)
	}
	for _, event := range []Event{{Task: "crash", State: "failed"}, {Task: "interrupted", State: "cancelled"}} {
		if err := report.finish(event); err != nil {
			t.Fatal(err)
		}
	}
	if !strings.Contains(console.String(), "interrupted cancelled") || !strings.Contains(console.String(), "crash failed") {
		t.Fatal(console.String())
	}
}

func TestConsoleShowsTheEndOfFailuresWithoutDiagnostics(t *testing.T) {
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
	for _, want := range []string{"test failed in ", "  test output\n  exit status 1\n", "link blocked by test\n"} {
		if !strings.Contains(shown, want) {
			t.Fatalf("console lacks %q:\n%s", want, shown)
		}
	}
	if strings.Contains(shown, "compile") {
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
	if err := report.finish(Event{Task: "build", State: "failed"}); err != nil {
		t.Fatal(err)
	}
	if console.String() != "live\n" {
		t.Fatalf("console showed more than the foreground action: %q", console.String())
	}
	if err := report.finish(Event{Task: "session", State: "passed"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(console.String(), "build failed in ") {
		t.Fatalf("deferred results were not shown: %q", console.String())
	}
}

func TestActionsAnnotateCompilerErrorsAndShowTheEndOfALongSuccess(t *testing.T) {
	var console bytes.Buffer
	report := &Report{Output: &console, Actions: true, Workspace: "/work"}
	for _, task := range []string{"compile", "long"} {
		if err := report.start(task, false); err != nil {
			t.Fatal(err)
		}
	}
	compile := &taskOutput{task: "compile", log: &bytes.Buffer{}, report: report}
	write(t, compile, "/work/core/View.swift:12:7: error: cannot find 'x' in scope\n",
		"/work/core/View.swift:12:7: error: cannot find 'x' in scope\n", "note: unrelated\n")
	long := &taskOutput{task: "long", log: &bytes.Buffer{}, report: report}
	for line := range shownLines + 5 {
		write(t, long, fmt.Sprintf("line %d\n", line))
	}
	if err := report.finish(Event{Task: "compile", State: "failed", Error: "exit status 1"}); err != nil {
		t.Fatal(err)
	}
	if err := report.finish(Event{Task: "long", State: "passed"}); err != nil {
		t.Fatal(err)
	}
	shown := console.String()
	annotation := "::error file=core/View.swift,line=12,col=7::cannot find 'x' in scope\n"
	if strings.Count(shown, annotation) != 1 {
		t.Fatalf("want one annotation %q:\n%s", annotation, shown)
	}
	if !strings.Contains(shown, "[5 earlier lines are in the run's logs]") || strings.Contains(shown, "line 4\n") ||
		!strings.Contains(shown, fmt.Sprintf("line %d\n", shownLines+4)) {
		t.Fatalf("a long success was not cut to its end:\n%s", shown[:min(len(shown), 400)])
	}
	action, lines := report.Failure("compile")
	if action != "compile" || len(lines) != 3 {
		t.Fatalf("failure kept %q %v", action, lines)
	}
}

func TestPulseNamesTheRunningActionsOldestFirst(t *testing.T) {
	var console bytes.Buffer
	report := &Report{Output: &console}
	for _, task := range []string{"skia", "cef"} {
		if err := report.start(task, false); err != nil {
			t.Fatal(err)
		}
	}
	report.started["skia"] = time.Now().Add(-6 * time.Minute)
	console.Reset()
	if err := report.pulse(); err != nil {
		t.Fatal(err)
	}
	if line := console.String(); !strings.HasPrefix(line, "running: skia 6m0s, cef ") {
		t.Fatalf("unexpected pulse %q", line)
	}
}
