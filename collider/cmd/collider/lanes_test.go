package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

const reportedLane = "test.Fixture.linux-x86_64"

// writeLaneRecord leaves the run record of one execution of the fixture
// lane under root: its trace, its plan and its test action's log. reported
// is what a failed test program said; empty is a pass.
func writeLaneRecord(t *testing.T, root, id, attempt, reported string) string {
	t.Helper()
	directory := filepath.Join(root, id)
	if err := os.MkdirAll(directory, 0755); err != nil {
		t.Fatal(err)
	}
	recorder, err := trace.Create(directory, trace.Header{ID: id, Host: "linux-x86_64", Attempt: attempt, Job: "tests"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	state := "executed"
	span := recorder.Begin(reportedLane, trace.SpanAction, trace.Event{Action: reportedLane + ".Fixture", Class: "test"})
	if reported != "" {
		state = "failed"
		span.Fail(errors.New(reported), false)
	} else {
		span.End(trace.Event{})
	}
	recorder.Emit(trace.Event{Kind: trace.KindTask, Task: reportedLane, Result: &trace.Task{
		Key: "0123abcd", Role: "linux-x86_64", State: state, Error: reported,
	}})
	if err := recorder.Finish(state); err != nil {
		t.Fatal(err)
	}
	for name, body := range map[string]string{
		"plan.json":     `{"tasks":[],"logs":{"` + reportedLane + `.Fixture":"task-0001.log"}}`,
		"task-0001.log": "the test program's output\n",
	} {
		if err := os.WriteFile(filepath.Join(directory, name), []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	return directory
}

func reportLanesOf(t *testing.T, arguments ...string) (string, error) {
	t.Helper()
	command := reportCommand()
	var output bytes.Buffer
	command.SetOut(&output)
	command.SetErr(&output)
	command.SetArgs(arguments)
	command.SilenceUsage, command.SilenceErrors = true, true
	err := command.Execute()
	return output.String(), err
}

// The report of a lane that failed and then passed shows the lane once, in
// words, as JSON and in a hosted job's summary, with the failure beside the
// pass and each one's log. Finding it is no failure of the report: the
// command succeeds, and decides nothing about a build.
func TestTheLaneReportShowsAFailureBesideItsPass(t *testing.T) {
	root := t.TempDir()
	t.Setenv("BITMEADOW_WORKSPACE_ROOT", root)
	failed := writeLaneRecord(t, root, "first", "7-1", "exit status 1")
	passed := writeLaneRecord(t, root, "second", "7-2", "")
	summary := filepath.Join(t.TempDir(), "summary.md")
	if err := os.WriteFile(summary, []byte("earlier steps\n"), 0644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("GITHUB_STEP_SUMMARY", summary)

	text, err := reportLanesOf(t, "--lanes", failed, passed)
	if err != nil {
		t.Fatalf("the report failed over what it found: %v", err)
	}
	if strings.Count(text, "\n"+reportedLane+"  linux-x86_64  local records\n") != 1 ||
		!strings.Contains(text, "2 records: 1 lanes failed and passed under one key, 0 failed with no pass among the records") ||
		!strings.Contains(text, "failed  assertion: exit status 1") || !strings.Contains(text, "passed  executed") ||
		!strings.Contains(text, "log of "+reportedLane+".Fixture: "+filepath.Join(failed, "task-0001.log")) ||
		!strings.Contains(text, "log of "+reportedLane+".Fixture: "+filepath.Join(passed, "task-0001.log")) {
		t.Fatalf("the text:\n%s", text)
	}

	// A directory of run records is every record in it.
	encoded, err := reportLanesOf(t, "--lanes", "--json", root)
	if err != nil {
		t.Fatal(err)
	}
	var report laneReport
	if err := json.Unmarshal([]byte(encoded), &report); err != nil {
		t.Fatalf("%v:\n%s", err, encoded)
	}
	if report.Records != 2 || len(report.Matches) != 1 || len(report.Unmatched) != 0 || report.Hosted != nil ||
		len(report.Matches[0].Observations) != 2 || report.Matches[0].Observations[0].Error != "exit status 1" ||
		report.Matches[0].Observations[1].Outcome != trace.OutcomePassed || report.Matches[0].Domain != localDomain {
		t.Fatalf("the JSON: %+v", report)
	}

	written, err := os.ReadFile(summary)
	if err != nil {
		t.Fatal(err)
	}
	// Both reports above appended to the summary, after what was there.
	if !strings.HasPrefix(string(written), "earlier steps\n") || strings.Count(string(written), "### Lane comparison") != 2 ||
		strings.Count(string(written), "`"+reportedLane+"` on linux-x86_64 in local records") != 2 ||
		!strings.Contains(string(written), "| failed | assertion: exit status 1 |") || !strings.Contains(string(written), "| passed | executed |") {
		t.Fatalf("the summary:\n%s", written)
	}
}

// A failure alone is reported as one, with no pass invented beside it, and
// the flags of the two reports are not mixed.
func TestTheLaneReportInventsNoPass(t *testing.T) {
	root := t.TempDir()
	t.Setenv("BITMEADOW_WORKSPACE_ROOT", root)
	t.Setenv("GITHUB_STEP_SUMMARY", "")
	failed := writeLaneRecord(t, root, "first", "7-1", "signal: segmentation fault (core dumped)")
	if err := os.Remove(filepath.Join(failed, "task-0001.log")); err != nil {
		t.Fatal(err)
	}
	text, err := reportLanesOf(t, "--lanes", failed)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(text, "1 records: 0 lanes failed and passed under one key, 1 failed with no pass among the records") ||
		!strings.Contains(text, "failed  crash: signal: segmentation fault (core dumped)") ||
		!strings.Contains(text, "log of "+reportedLane+".Fixture: not retained with the record") || strings.Contains(text, "  passed") {
		t.Fatalf("the text:\n%s", text)
	}
	for _, arguments := range [][]string{
		{"--lanes", "--trials", failed}, {"--lanes", "--jobs", "tests", failed}, {"--since", "24h", failed}, {"--requests", "10", failed},
	} {
		if _, err := reportLanesOf(t, arguments...); err == nil {
			t.Errorf("accepted %v", arguments)
		}
	}
	if _, err := reportLanesOf(t, "--lanes", filepath.Join(root, "absent")); err == nil {
		t.Error("compared a run that is not there")
	}
}
