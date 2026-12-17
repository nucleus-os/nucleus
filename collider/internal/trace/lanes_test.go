package trace

import (
	"bytes"
	"encoding/json"
	"slices"
	"strings"
	"testing"
	"time"
)

const fixtureLane = "test.Fixture.linux-x86_64"

// laneRun is one record's account of the fixture lane.
type laneRun struct {
	id, attempt string
	at          time.Time
	key, role   string
	// state is how the record settled the lane, or empty when it ends first.
	state, settled string
	// test is how the record's test action ended: passed, failed, cancelled,
	// open when the record ends inside it, or none when it holds no such
	// action. reported is what a failed action's program said.
	test, reported string
	// other are spans the record holds beside the test action.
	other  []Event
	header Header
}

func (run laneRun) record(domain string) Record {
	header := run.header
	header.ID, header.Attempt, header.Started = run.id, run.attempt, run.at
	header.Job = "tests"
	events := []Event{{Kind: KindBegin, Task: fixtureLane, Span: SpanExecute, ID: 1, At: 1e9, Executing: 3}}
	action := Event{Task: fixtureLane, Span: SpanAction, ID: 2, Action: fixtureLane + ".Fixture", Class: classTest}
	if run.test != "none" {
		begin := action
		begin.Kind, begin.At = KindBegin, 2e9
		events = append(events, begin)
	}
	if run.test == "passed" || run.test == "failed" || run.test == "cancelled" {
		end := action
		end.Kind, end.Start, end.At = KindEnd, 2e9, 5e9
		if run.test != "passed" {
			end.Outcome, end.Error = run.test, run.reported
		}
		events = append(events, end)
	}
	events = append(events, run.other...)
	if run.state != "" {
		events = append(events, Event{Kind: KindTask, Task: fixtureLane, At: 6e9, Result: &Task{
			Key: run.key, Role: run.role, State: run.state, Error: run.settled,
		}})
	}
	return Record{
		Run: Run{Header: header, Events: events}, Domain: domain, Source: run.id,
		Logs: map[string]string{fixtureLane + ".Fixture": run.id + "/task-0001.log"},
	}
}

var laneStart = time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)

func failedOnce() laneRun {
	return laneRun{
		id: "first", attempt: "7-1", at: laneStart, key: "key", role: "linux-x86_64",
		state: "failed", settled: "exit status 1", test: "failed", reported: "exit status 1",
	}
}

func passedNext() laneRun {
	return laneRun{
		id: "second", attempt: "7-2", at: laneStart.Add(time.Hour), key: "key", role: "linux-x86_64",
		state: "executed", test: "passed",
	}
}

func compared(records ...Record) Lanes {
	var observed []Observed
	for _, record := range records {
		observed = append(observed, Observe(record))
	}
	return CompareLanes(observed)
}

// A lane that failed and passed under one key is one comparison holding
// both executions, each with its own result, conditions and log. Which came
// first decides the order shown and not whether they are compared, and a
// record read twice is one record.
func TestAFailureAndAPassOfOneKeyAreOneComparison(t *testing.T) {
	failure, pass := failedOnce(), passedNext()
	failure.header.Image, pass.header.Image = "ubuntu24 20261201.1", "ubuntu24 20261208.1"
	lanes := compared(failure.record("example/build@main"), pass.record("example/build@main"), failure.record("example/build@main"))
	if lanes.Records != 2 || len(lanes.Matches) != 1 || len(lanes.Unmatched) != 0 {
		t.Fatalf("compared %+v", lanes)
	}
	match := lanes.Matches[0]
	if match.Lane != fixtureLane || match.Key != "key" || match.Role != "linux-x86_64" || match.Domain != "example/build@main" || len(match.Observations) != 2 {
		t.Fatalf("the comparison: %+v", match)
	}
	first, second := match.Observations[0], match.Observations[1]
	if first.Outcome != OutcomeFailed || first.Failure != FailureAssertion || first.Error != "exit status 1" ||
		first.Action != fixtureLane+".Fixture" || first.Attempt != "7-1" || first.Run != "first" || first.Seconds != 3 {
		t.Fatalf("the failure: %+v", first)
	}
	if second.Outcome != OutcomePassed || second.Failure != "" || second.State != "executed" || second.Attempt != "7-2" || second.Conditions.Executing != 3 {
		t.Fatalf("the pass: %+v", second)
	}
	if len(first.Logs) != 1 || first.Logs[0].Location != "first/task-0001.log" || second.Logs[0].Location != "second/task-0001.log" {
		t.Fatalf("each observation's own log: %+v, %+v", first.Logs, second.Logs)
	}
	if !slices.Contains(match.Differs, "image: ubuntu24 20261201.1, ubuntu24 20261208.1") {
		t.Fatalf("the conditions that differ: %v", match.Differs)
	}

	// A pass that the failure follows is the same evidence.
	failure.at = pass.at.Add(time.Hour)
	reversed := compared(pass.record("example/build@main"), failure.record("example/build@main"))
	if len(reversed.Matches) != 1 || reversed.Matches[0].Observations[0].Outcome != OutcomePassed || reversed.Matches[0].Observations[1].Outcome != OutcomeFailed {
		t.Fatalf("a failure after a pass: %+v", reversed)
	}
}

// Only another execution of the same lane's tests, under the same key, on
// the same role and in the same trust domain, is compared with a failure.
// Everything else the records hold of the lane is listed with why it is not.
func TestOnlyAnExecutionOfTheSameLaneIsCompared(t *testing.T) {
	const domain = "example/build@main"
	cases := []struct {
		name   string
		change func(*laneRun) string
		reason string
	}{
		{"another key", func(run *laneRun) string { run.key = "other"; return domain }, ExcludedKey},
		{"another role", func(run *laneRun) string { run.role = "macos-arm64"; return domain }, ExcludedRole},
		{"another trust domain", func(*laneRun) string { return "pull request someone/build:main" }, ExcludedDomain},
		{"a hit", func(run *laneRun) string { run.state, run.test = "hit", "none"; return domain }, ExcludedReused},
		{"a cached result", func(run *laneRun) string { run.state, run.test = "cached", "none"; return domain }, ExcludedReused},
		{"a handed off result", func(run *laneRun) string { run.state, run.test = "handed off", "none"; return domain }, ExcludedReused},
		{"a cancelled lane", func(run *laneRun) string { run.state, run.test = "cancelled", "cancelled"; return domain }, ExcludedCancelled},
		{"a blocked lane", func(run *laneRun) string { run.state, run.test = "blocked", "none"; return domain }, ExcludedBlocked},
		{"a record that ends inside the tests", func(run *laneRun) string { run.state, run.test = "", "open"; return domain }, ExcludedIncomplete},
		{"a lane that executed no test", func(run *laneRun) string { run.test = "none"; return domain }, ExcludedIncomplete},
		{"a failure before the tests", func(run *laneRun) string {
			run.state, run.settled, run.test = "failed", "the sandbox could not start", "none"
			return domain
		}, ExcludedRunner},
		{"a program that never reported", func(run *laneRun) string {
			run.state, run.test, run.reported = "failed", "failed", "fork/exec /lane/Fixture: no such file or directory"
			return domain
		}, ExcludedRunner},
		{"an input that never arrived", func(run *laneRun) string {
			run.state, run.settled, run.test = "failed", "fetch Fixture.tests: unexpected EOF", "none"
			run.other = []Event{{Kind: KindEnd, Task: "build.Fixture", Span: SpanTransfer, For: fixtureLane, ID: 9, Start: 1e9, At: 2e9, Outcome: "failed"}}
			return domain
		}, ExcludedTransfer},
		{"a pass that was not stored", func(run *laneRun) string {
			run.state, run.settled = "failed", "publish: the registry refused"
			run.other = []Event{{Kind: KindEnd, Task: fixtureLane, Span: SpanPublish, ID: 9, Start: 5e9, At: 6e9, Outcome: "failed"}}
			return domain
		}, ExcludedPublication},
	}
	for _, test := range cases {
		t.Run(test.name, func(t *testing.T) {
			other := passedNext()
			otherDomain := test.change(&other)
			lanes := compared(failedOnce().record(domain), other.record(otherDomain))
			if len(lanes.Matches) != 0 || len(lanes.Unmatched) != 1 {
				t.Fatalf("compared %+v", lanes)
			}
			failure := lanes.Unmatched[0]
			if failure.Key != "key" || failure.Domain != domain || len(failure.Observations) != 1 || failure.Observations[0].Outcome != OutcomeFailed {
				t.Fatalf("the failure: %+v", failure)
			}
			if len(failure.Excluded) != 1 || failure.Excluded[0].Reason != test.reason || failure.Excluded[0].Run != "second" {
				t.Fatalf("excluded %+v, want %s", failure.Excluded, test.reason)
			}
		})
	}
}

// What a record did with the lane under another key says nothing of the
// compared key: a result reused there is another key's, not a reuse of this
// one. Many settlements that share a reason print as their number and the
// latest of them, and the comparison keeps each.
func TestSettlementsUnderAnotherKeyAreAnotherKeys(t *testing.T) {
	const domain = "example/build@main"
	records := []Record{failedOnce().record(domain)}
	for i, id := range []string{"third", "fourth", "fifth"} {
		reused := passedNext()
		reused.id, reused.attempt, reused.at = id, "9-1", laneStart.Add(time.Duration(i+2)*time.Hour)
		reused.key, reused.state, reused.test = "other", "hit", "none"
		records = append(records, reused.record(domain))
	}
	own := passedNext()
	own.state, own.test = "hit", "none"
	records = append(records, own.record(domain))
	lanes := compared(records...)
	if len(lanes.Unmatched) != 1 || len(lanes.Unmatched[0].Excluded) != 4 {
		t.Fatalf("compared %+v", lanes)
	}
	reasons := map[string]int{}
	for _, exclusion := range lanes.Unmatched[0].Excluded {
		reasons[exclusion.Reason+" "+exclusion.Detail+" "+exclusion.Key]++
	}
	if reasons[ExcludedReused+" hit key"] != 1 || reasons[ExcludedKey+" "+ExcludedReused+" other"] != 3 {
		t.Fatalf("the reasons: %v", reasons)
	}
	var text bytes.Buffer
	if err := lanes.Write(&text); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(text.String(), "no observation, reused (hit): run 7 attempt 2, job tests, record second\n") ||
		!strings.Contains(text.String(), "no observation, another key (reused) in 3 records, most recently run 9 attempt 1, job tests, record fifth\n") {
		t.Fatalf("the text:\n%s", text.String())
	}
}

// A failure is of the test's body only when its program reported one. The
// kind is read from what the program's supervisor recorded.
func TestTheKindOfAFailureIsWhatTheProgramReported(t *testing.T) {
	for reported, kind := range map[string]string{
		"exit status 1":                                            FailureAssertion,
		"run Fixture: exit status 2":                               FailureAssertion,
		"exit status 139":                                          FailureCrash,
		"signal: segmentation fault (core dumped)":                 FailureCrash,
		"signal: killed":                                           FailureCrash,
		"command silent for 1h0m0s":                                FailureTimeout,
		"command silent for 30m0s\nits last output …":              FailureTimeout,
		"exec: \"swift-test\": executable file not found in $PATH": "",
		"exit status 1 while staging":                              "",
	} {
		if got := failureKind(reported); got != kind {
			t.Errorf("%q is %q, want %q", reported, got, kind)
		}
	}
	crash := failedOnce()
	crash.reported = "exit status 139"
	lanes := compared(crash.record("local"), passedNext().record("local"))
	if len(lanes.Matches) != 1 || lanes.Matches[0].Observations[0].Failure != FailureCrash {
		t.Fatalf("a crash: %+v", lanes)
	}
}

// A lane with several test actions fails as the first action that failed
// and links that action's log; its pass links every action's.
func TestAFailureNamesTheActionThatFailed(t *testing.T) {
	failure := failedOnce().record("local")
	second := Event{Task: fixtureLane, Span: SpanAction, ID: 3, Action: fixtureLane + ".Other", Class: classTest, Kind: KindEnd, Start: 5e9, At: 55e8}
	failure.Run.Events = slices.Insert(failure.Run.Events, 3, second)
	pass := passedNext().record("local")
	pass.Run.Events = slices.Insert(pass.Run.Events, 3, second)
	// The pass kept no log of the second action.
	lanes := compared(failure, pass)
	if len(lanes.Matches) != 1 {
		t.Fatalf("compared %+v", lanes)
	}
	failed, passed := lanes.Matches[0].Observations[0], lanes.Matches[0].Observations[1]
	if failed.Action != fixtureLane+".Fixture" || len(failed.Logs) != 1 || failed.Logs[0].Action != failed.Action {
		t.Fatalf("the failure's logs: %+v", failed)
	}
	if len(passed.Logs) != 2 || passed.Logs[1].Action != fixtureLane+".Other" || passed.Logs[1].Location != "" {
		t.Fatalf("the pass's logs: %+v", passed.Logs)
	}
	var text bytes.Buffer
	if err := lanes.Write(&text); err != nil || !strings.Contains(text.String(), "log of "+fixtureLane+".Other: not retained with the record") {
		t.Fatalf("a missing log reads as one: %v\n%s", err, text.String())
	}
}

// The comparison shows a lane once however it is printed, and the failure
// stays beside the pass in each form.
func TestAComparisonShowsALaneOnceWithItsFailure(t *testing.T) {
	lanes := compared(failedOnce().record("example/build@main"), passedNext().record("example/build@main"))
	var text, markdown bytes.Buffer
	if err := lanes.Write(&text); err != nil {
		t.Fatal(err)
	}
	lanes.WriteMarkdown(&markdown, 0)
	encoded, err := json.Marshal(lanes)
	if err != nil {
		t.Fatal(err)
	}
	// Each form heads a lane's comparison with its key.
	headings := map[string]string{text.String(): "  key key\n", markdown.String(): ", key `key`\n"}
	for printed, heading := range headings {
		name := "text"
		if printed == markdown.String() {
			name = "markdown"
		}
		if strings.Count(printed, heading) != 1 {
			t.Errorf("the %s shows the lane other than once:\n%s", name, printed)
		}
		if !strings.Contains(printed, "assertion: exit status 1") || !strings.Contains(printed, "executed") {
			t.Errorf("the %s lost an outcome:\n%s", name, printed)
		}
	}
	var decoded Lanes
	if err := json.Unmarshal(encoded, &decoded); err != nil || len(decoded.Matches) != 1 || len(decoded.Unmatched) != 0 ||
		decoded.Matches[0].Observations[0].Error != "exit status 1" || decoded.Matches[0].Observations[1].Outcome != OutcomePassed {
		t.Fatalf("the JSON: %v\n%s", err, encoded)
	}

	// A summary too small for every lane keeps the lane that failed and
	// passed, and counts the lane it leaves out.
	alone := failedOnce()
	alone.id, alone.key = "third", "other"
	both := compared(failedOnce().record("example/build@main"), passedNext().record("example/build@main"), alone.record("example/build@main"))
	var bounded bytes.Buffer
	both.WriteMarkdown(&bounded, markdown.Len())
	if !strings.Contains(bounded.String(), ", key `key`\n") || strings.Contains(bounded.String(), ", key `other`\n") ||
		!strings.Contains(bounded.String(), "1 more lanes do not fit in this summary") ||
		!strings.Contains(bounded.String(), "1 lanes failed and passed under one key, and 1 failed with no pass") {
		t.Fatalf("a bounded summary:\n%s", bounded.String())
	}
}
