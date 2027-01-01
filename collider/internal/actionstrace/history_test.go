package actionstrace

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

const hostedLane = "test.Fixture.linux-x86_64"

// laneRecord is one job's run record of the fixture lane: its trace, its
// plan, and its test action's log unless the record kept none.
type laneRecord struct {
	id, attempt, job string
	key, state       string
	// reported is what a failed test program said; empty is a pass.
	reported string
	// reused says the run took the lane's result and ran no test.
	reused bool
	noLog  bool
}

func (record laneRecord) files(t *testing.T) map[string]string {
	t.Helper()
	action := trace.Event{Task: hostedLane, Span: trace.SpanAction, ID: 1, Action: hostedLane + ".Fixture", Class: "test"}
	begin, end := action, action
	begin.Kind, begin.At = trace.KindBegin, 1e9
	end.Kind, end.Start, end.At = trace.KindEnd, 1e9, 3e9
	if record.reported != "" {
		end.Outcome, end.Error = "failed", record.reported
	}
	events := []trace.Event{{Kind: trace.KindRun, Run: &trace.Header{
		ID: record.id, Started: time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC), Host: "linux-x86_64",
		Attempt: record.attempt, Job: record.job, Image: "ubuntu24 20261201.1",
	}}}
	if !record.reused {
		events = append(events, begin, end)
	}
	events = append(events, trace.Event{Kind: trace.KindTask, Task: hostedLane, At: 4e9, Result: &trace.Task{
		Key: record.key, Role: "linux-x86_64", State: record.state, Error: record.reported,
	}})
	var body strings.Builder
	for _, event := range events {
		line, err := json.Marshal(event)
		if err != nil {
			t.Fatal(err)
		}
		body.Write(line)
		body.WriteByte('\n')
	}
	files := map[string]string{
		record.id + "/trace.jsonl": body.String(),
		record.id + "/plan.json":   `{"tasks":[],"logs":{"` + hostedLane + `.Fixture":"task-0001.log"}}`,
	}
	if !record.noLog && !record.reused {
		files[record.id+"/task-0001.log"] = "the test program's output\n"
	}
	return files
}

func archiveOf(t *testing.T, records ...laneRecord) []byte {
	t.Helper()
	var buffer bytes.Buffer
	writer := zip.NewWriter(&buffer)
	for _, record := range records {
		for name, body := range record.files(t) {
			entry, err := writer.Create(name)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := entry.Write([]byte(body)); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	return buffer.Bytes()
}

// hostedRun is what GitHub says of one run of example/build.
type hostedRun struct {
	id, attempts              int
	event, branch, conclusion string
	// head is the repository the run's commit is in; empty is example/build.
	head    string
	created time.Time
	// jobs lists each attempt's jobs as "ID NAME CONCLUSION".
	jobs map[int][]string
	// artifacts are the run's uploaded run records, of every attempt.
	artifacts []hostedArtifact
}

type hostedArtifact struct {
	id      int64
	name    string
	data    []byte
	expired bool
	digest  string
	// size is what GitHub says the archive weighs, when not what it does.
	size int64
}

func (run hostedRun) info() map[string]any {
	return map[string]any{
		"id": run.id, "run_attempt": run.attempts, "event": run.event, "head_branch": run.branch,
		"head_sha": fmt.Sprintf("revision-%d", run.id), "conclusion": run.conclusion,
		"created_at":      run.created.Format(time.RFC3339),
		"head_repository": map[string]any{"full_name": cmpOr(run.head, "example/build")},
	}
}

func cmpOr(value, fallback string) string {
	if value == "" {
		return fallback
	}
	return value
}

// github serves runs as GitHub's API does and records what was asked.
func github(t *testing.T, runs ...hostedRun) (*Reader, *[]string) {
	t.Helper()
	asked := &[]string{}
	// A reading asks several questions at once.
	var asking sync.Mutex
	const prefix = "/repos/example/build/actions/"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.Header.Get("Authorization") != "Bearer fixture" || !strings.HasPrefix(r.URL.Path, prefix) {
			t.Errorf("unexpected request %s %s", r.Method, r.URL)
			http.NotFound(w, r)
			return
		}
		path := strings.TrimPrefix(r.URL.Path, prefix)
		asking.Lock()
		*asked = append(*asked, path)
		asking.Unlock()
		if path == "runs" {
			since, err := time.Parse(time.RFC3339, strings.TrimPrefix(r.URL.Query().Get("created"), ">="))
			if r.URL.Query().Get("branch") != "main" || err != nil {
				t.Errorf("the listing asked for %s", r.URL.RawQuery)
			}
			var listed []map[string]any
			if r.URL.Query().Get("page") == "1" {
				for _, run := range runs {
					if !run.created.Before(since) {
						listed = append(listed, run.info())
					}
				}
			}
			json.NewEncoder(w).Encode(map[string]any{"workflow_runs": listed})
			return
		}
		for _, run := range runs {
			for _, held := range run.artifacts {
				if path == fmt.Sprintf("artifacts/%d/zip", held.id) {
					w.Write(held.data)
					return
				}
			}
			base := fmt.Sprintf("runs/%d", run.id)
			switch path {
			case base:
				json.NewEncoder(w).Encode(run.info())
				return
			case base + "/artifacts":
				listed := []map[string]any{}
				for _, held := range run.artifacts {
					digest := held.digest
					if digest == "" {
						digest = fmt.Sprintf("sha256:%x", sha256.Sum256(held.data))
					}
					size := held.size
					if size == 0 {
						size = int64(len(held.data))
					}
					listed = append(listed, map[string]any{
						"id": held.id, "name": held.name, "digest": digest, "expired": held.expired, "size_in_bytes": size,
					})
				}
				json.NewEncoder(w).Encode(map[string]any{"artifacts": listed})
				return
			}
			for attempt, jobs := range run.jobs {
				if path != fmt.Sprintf("%s/attempts/%d/jobs", base, attempt) {
					continue
				}
				listed := []map[string]any{}
				for _, job := range jobs {
					var id int64
					var name, conclusion string
					fmt.Sscan(job, &id, &name, &conclusion)
					listed = append(listed, map[string]any{
						"id": id, "name": name, "conclusion": conclusion,
						"html_url": fmt.Sprintf("https://github.com/example/build/actions/runs/%d/job/%d", run.id, id),
					})
				}
				json.NewEncoder(w).Encode(map[string]any{"jobs": listed})
				return
			}
		}
		t.Errorf("unexpected endpoint %s", path)
		http.NotFound(w, r)
	}))
	t.Cleanup(server.Close)
	return &Reader{client: server.Client(), token: "fixture", api: server.URL + "/"}, asked
}

var day = time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)

// A run whose lane failed in its first attempt and passed in its second.
func rerun(t *testing.T) hostedRun {
	return hostedRun{
		id: 21, attempts: 2, event: "push", branch: "main", conclusion: "success", created: day,
		jobs: map[int][]string{1: {"101 tests failure", "100 plan success"}, 2: {"102 tests success", "103 plan success"}},
		artifacts: []hostedArtifact{
			{id: 8, name: "collider-runs-tests", data: archiveOf(t, laneRecord{id: "one", attempt: "21-1", job: "tests", key: "key", state: "failed", reported: "exit status 1"})},
			{id: 9, name: "collider-runs-tests", data: archiveOf(t, laneRecord{id: "two", attempt: "21-2", job: "tests", key: "key", state: "executed", noLog: true})},
			{id: 10, name: "unrelated", data: []byte("not an archive")},
		},
	}
}

// The attempts of one run are separate executions: each record is placed in
// its own attempt and job, both jobs keep their own identity though GitHub
// shows them under one name, and each observation links its own log. A
// record with no log says so and remains what its trace says it is.
func TestTheAttemptsOfARunAreSeparateExecutions(t *testing.T) {
	reader, _ := github(t, rerun(t))
	if err := reader.ReadRun(t.Context(), "https://github.com/example/build/actions/runs/21"); err != nil {
		t.Fatal(err)
	}
	history := reader.History
	if len(history.Attempts) != 2 || history.Attempts[0].Records != 1 || history.Attempts[1].Records != 1 ||
		history.Attempts[0].Domain != "example/build@main" || len(history.Unavailable) != 0 {
		t.Fatalf("read %+v", history)
	}
	lanes := trace.CompareLanes(history.Observed)
	if lanes.Records != 2 || len(lanes.Matches) != 1 || len(lanes.Matches[0].Observations) != 2 {
		t.Fatalf("compared %+v", lanes)
	}
	failure, pass := lanes.Matches[0].Observations[0], lanes.Matches[0].Observations[1]
	if lanes.Matches[0].Domain != "example/build@main" || failure.Outcome != trace.OutcomeFailed || pass.Outcome != trace.OutcomePassed {
		t.Fatalf("the comparison: %+v", lanes.Matches[0])
	}
	if failure.Job != pass.Job || failure.JobID != 101 || pass.JobID != 102 ||
		failure.JobURL != "https://github.com/example/build/actions/runs/21/job/101" || pass.JobURL != "https://github.com/example/build/actions/runs/21/job/102" {
		t.Fatalf("two jobs of one name: %+v, %+v", failure, pass)
	}
	if failure.Logs[0].Location != "https://github.com/example/build/actions/runs/21/artifacts/8 (one/task-0001.log)" || pass.Logs[0].Location != "" {
		t.Fatalf("the logs: %+v, %+v", failure.Logs, pass.Logs)
	}

	// One attempt of the run is one execution, and no comparison.
	alone, _ := github(t, rerun(t))
	if err := alone.ReadRun(t.Context(), "https://github.com/example/build/actions/runs/21/attempts/1"); err != nil {
		t.Fatal(err)
	}
	if lanes := trace.CompareLanes(alone.History.Observed); len(alone.History.Attempts) != 1 || len(lanes.Matches) != 0 || len(lanes.Unmatched) != 1 {
		t.Fatalf("one attempt: %+v, %+v", alone.History, lanes)
	}
}

// Two jobs of one attempt that share a name are told apart by their
// records and by nothing GitHub says: neither record is given a job.
func TestJobsThatShareANameInOneAttemptAreNotGuessed(t *testing.T) {
	run := rerun(t)
	run.attempts = 1
	run.jobs = map[int][]string{1: {"101 tests failure", "104 tests success"}}
	run.artifacts = []hostedArtifact{{id: 8, name: "collider-runs-tests", data: archiveOf(t,
		laneRecord{id: "one", attempt: "21-1", job: "tests", key: "key", state: "failed", reported: "exit status 1"},
		laneRecord{id: "two", attempt: "21-1", job: "tests", key: "key", state: "executed"},
	)}}
	reader, _ := github(t, run)
	if err := reader.ReadRun(t.Context(), "https://github.com/example/build/actions/runs/21"); err != nil {
		t.Fatal(err)
	}
	lanes := trace.CompareLanes(reader.History.Observed)
	if lanes.Records != 2 || len(lanes.Matches) != 1 || len(lanes.Matches[0].Observations) != 2 {
		t.Fatalf("compared %+v", lanes)
	}
	for _, observation := range lanes.Matches[0].Observations {
		if observation.JobID != 0 || observation.JobURL != "" {
			t.Fatalf("a guessed job: %+v", observation)
		}
	}
	if first, second := lanes.Matches[0].Observations[0], lanes.Matches[0].Observations[1]; first.Run == second.Run {
		t.Fatalf("two records read as one: %+v", lanes.Matches[0].Observations)
	}
}

// What GitHub says of a run places its records. A pull request's records
// are its own domain however its branch is named and whatever they claim,
// and its pass is compared with no failure on the branch.
func TestAPullRequestsRecordsAreAnotherDomain(t *testing.T) {
	failing := rerun(t)
	failing.attempts, failing.conclusion = 1, "failure"
	failing.jobs = map[int][]string{1: {"101 tests failure"}}
	failing.artifacts = failing.artifacts[:1]
	for name, change := range map[string]func(*hostedRun) string{
		"a fork's branch of the same name": func(run *hostedRun) string {
			run.head = "someone/build"
			return "pull request someone/build:main"
		},
		"a pull request from the repository": func(run *hostedRun) string {
			run.event, run.branch = "pull_request", "topic"
			return "pull request example/build:topic"
		},
		"a pull request's privileged event": func(run *hostedRun) string {
			run.event, run.head = "pull_request_target", "someone/build"
			return "pull request someone/build:main"
		},
	} {
		t.Run(name, func(t *testing.T) {
			passing := hostedRun{
				id: 22, attempts: 1, event: "push", branch: "main", conclusion: "success", created: day,
				jobs: map[int][]string{1: {"201 tests success"}},
				artifacts: []hostedArtifact{{id: 18, name: "collider-runs-tests", data: archiveOf(t,
					laneRecord{id: "three", attempt: "22-1", job: "tests", key: "key", state: "executed"})}},
			}
			domain := change(&passing)
			reader, _ := github(t, failing, passing)
			for _, address := range []string{"https://github.com/example/build/actions/runs/21", "https://github.com/example/build/actions/runs/22"} {
				if err := reader.ReadRun(t.Context(), address); err != nil {
					t.Fatal(err)
				}
			}
			if got := reader.History.Attempts[1].Domain; got != domain {
				t.Fatalf("the domain is %q, want %q", got, domain)
			}
			lanes := trace.CompareLanes(reader.History.Observed)
			if len(lanes.Matches) != 0 || len(lanes.Unmatched) != 1 || len(lanes.Unmatched[0].Excluded) != 1 ||
				lanes.Unmatched[0].Excluded[0].Reason != trace.ExcludedDomain || lanes.Unmatched[0].Excluded[0].Domain != domain {
				t.Fatalf("compared %+v", lanes)
			}
		})
	}
}

// Evidence that cannot be read is listed as unavailable and counts for
// nothing: an expired record, a record GitHub never held, an artifact that
// is not what its digest says, and a record filed under another job.
func TestUnreadableRecordsAreUnavailableAndNeverAPass(t *testing.T) {
	cases := map[string]struct {
		change func(*hostedRun)
		reason string
	}{
		"expired": {func(run *hostedRun) { run.artifacts[1].expired = true }, "it failed and its run records expired"},
		// The first attempt's record is listed under the job's name, and
		// an archive can hold records in a form no longer written.
		"never uploaded": {func(run *hostedRun) { run.artifacts = run.artifacts[:1] }, "it failed and the run records GitHub lists for its job hold none of this attempt"},
		"holds none":     {func(run *hostedRun) { run.artifacts[1].data = archiveOf(t) }, "it failed and the run records GitHub lists for its job hold none of this attempt"},
		"altered":        {func(run *hostedRun) { run.artifacts[1].digest = "sha256:bad" }, "its run records could not be read: digest mismatch"},
		"too large":      {func(run *hostedRun) { run.artifacts[1].size = 65 << 20 }, "its run records are 65 MiB, more than a reading takes"},
		"another job's":  {func(run *hostedRun) { run.artifacts[1].name = "collider-runs-plan" }, "its artifact holds another job's record or one read already"},
	}
	for name, test := range cases {
		t.Run(name, func(t *testing.T) {
			// The first attempt's lane failed; the second attempt's job
			// failed too, and what its lane did cannot be read.
			run := rerun(t)
			run.conclusion = "failure"
			run.jobs[2] = []string{"102 tests failure", "103 plan success"}
			test.change(&run)
			reader, asked := github(t, run)
			if err := reader.ReadRun(t.Context(), "https://github.com/example/build/actions/runs/21"); err != nil {
				t.Fatal(err)
			}
			if name == "too large" && slices.Contains(*asked, "artifacts/9/zip") {
				t.Fatalf("the reading asked for an archive it would refuse: %v", *asked)
			}
			history := reader.History
			if !slices.ContainsFunc(history.Unavailable, func(missing Unavailable) bool {
				return missing.Run == 21 && strings.Contains(missing.Reason, test.reason)
			}) {
				t.Fatalf("unavailable %+v, want %q", history.Unavailable, test.reason)
			}
			lanes := trace.CompareLanes(history.Observed)
			if lanes.Records != 1 || len(lanes.Matches) != 0 || len(lanes.Unmatched) != 1 {
				t.Fatalf("compared %+v", lanes)
			}
			var text, markdown bytes.Buffer
			history.WriteUnavailable(&text)
			history.WriteUnavailableMarkdown(&markdown, 1)
			if !strings.Contains(text.String(), "unavailable: run 21") || !strings.Contains(markdown.String(), "never counted as a pass") {
				t.Fatalf("the reading hides what it could not read:\n%s\n%s", text.String(), markdown.String())
			}
		})
	}
}

// A failed job owes a run record only if it is a job that leaves one. A job
// that never records holds no lane, and a cancelled job reported no failure:
// neither is missing evidence. A recording job's silence in a later run is.
func TestOnlyAJobThatRecordsOwesARecord(t *testing.T) {
	run := rerun(t)
	run.jobs = map[int][]string{
		1: {"101 tests failure", "105 publish failure", "106 consumer cancelled"},
		2: {"102 tests success", "107 publish failure"},
	}
	later := hostedRun{
		id: 23, attempts: 1, event: "push", branch: "main", conclusion: "failure", created: day,
		jobs: map[int][]string{1: {"231 tests failure", "232 publish failure"}},
	}
	reader, _ := github(t, run, later)
	for _, address := range []string{"https://github.com/example/build/actions/runs/23", "https://github.com/example/build/actions/runs/21"} {
		if err := reader.ReadRun(t.Context(), address); err != nil {
			t.Fatal(err)
		}
	}
	// The later run was read first: its tests job is owed a record once the
	// earlier run shows that the job records.
	missing := reader.History.Unavailable
	if len(missing) != 1 || missing[0].Run != 23 || missing[0].Job != "tests" || missing[0].JobID != 231 ||
		missing[0].Reason != "it failed and GitHub lists no run record of it" {
		t.Fatalf("unavailable %+v", missing)
	}
}

// A branch's retained runs are read where a lane can have failed: every
// attempt of each run with a failed job. A run that passed in its only
// attempt is counted and never opened, a run that was only cancelled holds
// no failure, a fork's run on a branch of the same name is not the branch,
// and a reading that reaches its request budget says what it left unread.
func TestABranchsRetainedRunsAreReadWhereALaneFailed(t *testing.T) {
	passed := hostedRun{id: 30, attempts: 1, event: "push", branch: "main", conclusion: "success", created: day.Add(4 * time.Hour)}
	cancelled := hostedRun{
		id: 31, attempts: 1, event: "push", branch: "main", conclusion: "cancelled", created: day.Add(3 * time.Hour),
		jobs: map[int][]string{1: {"301 tests cancelled"}},
	}
	fork := hostedRun{id: 32, attempts: 1, event: "pull_request", branch: "main", head: "someone/build", conclusion: "failure", created: day.Add(2 * time.Hour)}
	failed := rerun(t)
	failed.created = day.Add(time.Hour)
	older := hostedRun{
		id: 33, attempts: 1, event: "schedule", branch: "main", conclusion: "failure", created: day,
		jobs: map[int][]string{1: {"331 tests failure"}},
		artifacts: []hostedArtifact{{id: 28, name: "collider-runs-tests", data: archiveOf(t,
			laneRecord{id: "four", attempt: "33-1", job: "tests", key: "other", state: "failed", reported: "exit status 139"})}},
	}

	reader, asked := github(t, passed, cancelled, fork, failed, older)
	if err := reader.ReadBranch(t.Context(), "https://github.com/example/build/tree/main", day); err != nil {
		t.Fatal(err)
	}
	window := reader.History.Window
	if window.Runs != 4 || window.Passed != 1 || window.Clean != 1 || window.Read != 2 || window.Unread != 0 || window.Requests != len(*asked) {
		t.Fatalf("the window: %+v after %v", window, *asked)
	}
	if slices.ContainsFunc(*asked, func(path string) bool {
		return strings.HasPrefix(path, "runs/30") || strings.HasPrefix(path, "runs/32")
	}) {
		t.Fatalf("the reading opened a run with nothing to read: %v", *asked)
	}
	lanes := trace.CompareLanes(reader.History.Observed)
	if len(lanes.Matches) != 1 || lanes.Matches[0].Key != "key" || len(lanes.Unmatched) != 1 || lanes.Unmatched[0].Key != "other" ||
		lanes.Unmatched[0].Observations[0].Failure != trace.FailureCrash {
		t.Fatalf("compared %+v", lanes)
	}

	// Newest first, a budget leaves the oldest unread and says so.
	bounded, _ := github(t, passed, cancelled, fork, failed, older)
	bounded.Budget = 3
	if err := bounded.ReadBranch(t.Context(), "https://github.com/example/build/tree/main", day); err != nil {
		t.Fatal(err)
	}
	window = bounded.History.Window
	if window.Read != 1 || window.Unread != 1 || len(bounded.History.Attempts) != 2 || bounded.History.Attempts[0].Run != 21 {
		t.Fatalf("a bounded reading: %+v, %+v", window, bounded.History.Attempts)
	}
	var text bytes.Buffer
	bounded.History.Write(&text)
	if !strings.Contains(text.String(), "the 1 oldest runs with a possible failure are unread: the branch's runs had taken their 3 of the reading's 3 requests") {
		t.Fatalf("a bounded reading hides what it left:\n%s", text.String())
	}
}

// A lane that fails fails its job, so a branch reading takes the records of
// the jobs that failed and leaves the others where they are. A lane that
// passed in a job that never failed is found through the product store, and
// the reading of that run takes what the first reading left, each archive
// once. Requests are kept back for it: a reading that spent everything on
// the branch's runs could follow no failure to its pass.
func TestABranchReadingTakesTheRecordsOfFailedJobs(t *testing.T) {
	// The sweep failed the lane, and the push that built its key passed it
	// in one job while another of its jobs failed.
	sweep := hostedRun{
		id: 50, attempts: 1, event: "schedule", branch: "main", conclusion: "failure", created: day.Add(time.Hour),
		jobs: map[int][]string{1: {"501 reproduce failure", "502 inventory success"}},
		artifacts: []hostedArtifact{
			{id: 51, name: "collider-runs-reproduce", data: archiveOf(t,
				laneRecord{id: "six", attempt: "50-1", job: "reproduce", key: "key", state: "failed", reported: "exit status 1"})},
			{id: 52, name: "collider-runs-inventory", data: archiveOf(t,
				laneRecord{id: "seven", attempt: "50-1", job: "inventory", key: "unrelated", state: "executed"})},
		},
	}
	push := hostedRun{
		id: 60, attempts: 1, event: "push", branch: "main", conclusion: "failure", created: day,
		jobs: map[int][]string{1: {"601 tests success", "602 sanitize failure"}},
		artifacts: []hostedArtifact{
			{id: 61, name: "collider-runs-tests", data: archiveOf(t,
				laneRecord{id: "eight", attempt: "60-1", job: "tests", key: "key", state: "executed"})},
			{id: 62, name: "collider-runs-sanitize", data: archiveOf(t,
				laneRecord{id: "nine", attempt: "60-1", job: "sanitize", key: "sanitized", state: "failed", reported: "exit status 1"})},
		},
	}
	count := func(asked []string, path string) (count int) {
		for _, other := range asked {
			if other == path {
				count++
			}
		}
		return count
	}
	built := func(_ context.Context, key string) (string, bool, error) {
		return "https://github.com/example/build/actions/runs/60/attempts/1", key == "key", nil
	}

	reader, asked := github(t, sweep, push)
	if err := reader.ReadBranch(t.Context(), "https://github.com/example/build/tree/main", day); err != nil {
		t.Fatal(err)
	}
	if count(*asked, "artifacts/52/zip")+count(*asked, "artifacts/61/zip") != 0 {
		t.Fatalf("the reading took the records of jobs that did not fail: %v", *asked)
	}
	before := trace.CompareLanes(reader.History.Observed)
	if len(before.Matches) != 0 || len(before.Unmatched) != 2 {
		t.Fatalf("before following: %+v", before)
	}
	reader.Follow(t.Context(), before.Unmatched, built)
	after := trace.CompareLanes(reader.History.Observed)
	if len(after.Matches) != 1 || after.Matches[0].Key != "key" || len(after.Unmatched) != 1 || after.Unmatched[0].Key != "sanitized" {
		t.Fatalf("after following: %+v", after)
	}
	for _, archive := range []string{"artifacts/51/zip", "artifacts/61/zip", "artifacts/62/zip"} {
		if count(*asked, archive) != 1 {
			t.Fatalf("%s was asked for %d times: %v", archive, count(*asked, archive), *asked)
		}
	}
	var records int
	for _, attempt := range reader.History.Attempts {
		records += attempt.Records
	}
	if len(reader.History.Attempts) != 2 || records != 3 {
		t.Fatalf("the attempts read: %+v", reader.History.Attempts)
	}

	// Seven requests read both runs' failed jobs. A budget of twelve gives
	// the branch ten of them and keeps two, so the store's answer is still
	// read; a budget of seven is spent before it, and the note says so.
	for budget, followed := range map[int]bool{12: true, 7: false} {
		bounded, _ := github(t, sweep, push)
		bounded.Budget = budget
		if err := bounded.ReadBranch(t.Context(), "https://github.com/example/build/tree/main", day); err != nil {
			t.Fatal(err)
		}
		if window := bounded.History.Window; window.Read != 2 || window.Unread != 0 || window.Requests != 7 {
			t.Fatalf("a budget of %d: %+v", budget, window)
		}
		notes := bounded.Follow(t.Context(), trace.CompareLanes(bounded.History.Observed).Unmatched, built)
		if matched := len(trace.CompareLanes(bounded.History.Observed).Matches) == 1; matched != followed {
			t.Fatalf("a budget of %d followed the failure: %v (%q)", budget, matched, notes["key"])
		}
		if !followed && !strings.Contains(notes["key"], "That run's records are unread: the reading had made its 7 requests.") {
			t.Fatalf("an unfollowed failure hides why: %q", notes["key"])
		}
	}
}

// A lane that failed on the branch with no pass among its failed runs is
// followed to the run the product store names as its key's producer, and
// that run's own record of the lane is what is compared. The store's
// answer is no pass: a producer whose record reused the result, a key the
// store does not hold, and a producer elsewhere all leave the failure
// unmatched, each with what was learned.
func TestAFailureIsFollowedToTheRunThatBuiltItsKey(t *testing.T) {
	failing := hostedRun{
		id: 33, attempts: 1, event: "schedule", branch: "main", conclusion: "failure", created: day,
		jobs: map[int][]string{1: {"331 tests failure"}},
		artifacts: []hostedArtifact{{id: 28, name: "collider-runs-tests", data: archiveOf(t,
			laneRecord{id: "four", attempt: "33-1", job: "tests", key: "key", state: "failed", reported: "exit status 1"})}},
	}
	producer := func(state string, reused bool) hostedRun {
		return hostedRun{
			id: 40, attempts: 2, event: "push", branch: "main", conclusion: "success", created: day.Add(-30 * 24 * time.Hour),
			jobs: map[int][]string{1: {"401 tests failure"}, 2: {"402 tests success"}},
			artifacts: []hostedArtifact{{id: 48, name: "collider-runs-tests", data: archiveOf(t,
				laneRecord{id: "five", attempt: "40-2", job: "tests", key: "key", state: state, reused: reused})}},
		}
	}
	const built = "https://github.com/example/build/actions/runs/40/attempts/2"
	answer := func(invocation string, stored bool) Producer {
		return func(_ context.Context, key string) (string, bool, error) {
			if key != "key" {
				t.Errorf("asked for %q", key)
			}
			return invocation, stored, nil
		}
	}
	cases := []struct {
		name     string
		producer hostedRun
		answer   Producer
		matched  bool
		note     string
	}{
		{"its record ran the tests", producer("executed", false), answer(built, true), true, "was built by " + built},
		{"its record reused the result", producer("hit", true), answer(built, true), false, "was built by " + built},
		{"the store holds nothing", producer("executed", false), answer("", false), false, "holds nothing under this key"},
		{"the producer is elsewhere", producer("executed", false), answer("https://github.com/someone/build/actions/runs/40/attempts/2", true), false, "which is no run attempt of example/build"},
		{"the store cannot say", producer("executed", false), func(context.Context, string) (string, bool, error) {
			return "", false, fmt.Errorf("the proof names another repository")
		}, false, "could not name the run that built this key: the proof names another repository"},
	}
	for _, test := range cases {
		t.Run(test.name, func(t *testing.T) {
			// The producer is older than the window: only the store leads to it.
			reader, asked := github(t, failing, test.producer)
			if err := reader.ReadBranch(t.Context(), "https://github.com/example/build/tree/main", day.Add(-time.Hour)); err != nil {
				t.Fatal(err)
			}
			before := trace.CompareLanes(reader.History.Observed)
			if len(before.Matches) != 0 || len(before.Unmatched) != 1 {
				t.Fatalf("before following: %+v", before)
			}
			notes := reader.Follow(t.Context(), before.Unmatched, test.answer)
			if !strings.Contains(notes["key"], test.note) {
				t.Fatalf("the note %q lacks %q", notes["key"], test.note)
			}
			after := trace.CompareLanes(reader.History.Observed)
			if (len(after.Matches) == 1) != test.matched || len(after.Matches)+len(after.Unmatched) != 1 {
				t.Fatalf("after following: %+v", after)
			}
			if test.matched {
				pass := after.Matches[0].Observations[0]
				if pass.Outcome != trace.OutcomePassed || pass.Attempt != "40-2" || pass.JobID != 402 {
					t.Fatalf("the producer's pass: %+v", pass)
				}
			}
			if reader.History.Window.Requests != len(*asked) {
				t.Fatalf("the window counts %d requests of %d", reader.History.Window.Requests, len(*asked))
			}
		})
	}
}
