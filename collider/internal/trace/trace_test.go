package trace

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// A trace survives its writer: a final line cut short is dropped, every
// whole event before it is kept, and free-form text is redacted on the way
// in.
func TestATraceKeepsEveryWholeEvent(t *testing.T) {
	directory := t.TempDir()
	recorder, err := Create(directory, Header{ID: "run", Host: "linux-x86_64"}, func(value string) string {
		return strings.ReplaceAll(value, "/home/someone", "~")
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { recorder.Finish("interrupted") })
	span := recorder.Begin("task", SpanExecute, Event{Executing: 1})
	recorder.Begin("task", SpanAction, Event{Action: "task.compile", Class: "compile"})
	// Longer than the coarsest clock among the hosts ticks.
	time.Sleep(20 * time.Millisecond)
	span.Fail(os.ErrNotExist, false)
	recorder.Emit(Event{Kind: KindTask, Task: "task", Result: &Task{State: "failed", Error: "/home/someone/file is missing"}})
	file, err := os.OpenFile(filepath.Join(directory, File), os.O_WRONLY|os.O_APPEND, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := file.WriteString(`{"kind":"end","task":"ta`); err != nil {
		t.Fatal(err)
	}
	file.Close()

	run, err := Load(directory)
	if err != nil {
		t.Fatal(err)
	}
	if run.Finished || len(run.Events) != 4 || run.Header.Host != "linux-x86_64" {
		t.Fatalf("loaded %+v", run)
	}
	if got := run.Events[3].Result.Error; got != "~/file is missing" {
		t.Fatalf("the error was not redacted: %q", got)
	}
	summary := Summarize([]Run{run})
	if len(summary.Unknown) != 1 || summary.Unknown[0].Action != "task.compile" || summary.FailedSeconds <= 0 {
		t.Fatalf("summary %+v", summary)
	}
	if summary.Runs[0].State != "interrupted" || summary.Runs[0].PeakExecuting != 1 {
		t.Fatalf("run %+v", summary.Runs[0])
	}
}

// A consumer that saw a product before its producer's clock says it
// existed bounds the two clocks' disagreement, and the handoff is clamped
// rather than negative.
func TestJoinedClocksBoundTheirDisagreement(t *testing.T) {
	producer := Run{Header: Header{ID: "producer"}, Finished: true, End: 2e9, Events: []Event{
		{Kind: KindEnd, Task: "product", Span: SpanExecute, Start: 1, At: 2e9},
		{Kind: KindTask, Task: "product", At: 2e9, Result: &Task{Key: "k", State: "executed"}},
	}}
	consumer := Run{Header: Header{ID: "consumer"}, Finished: true, End: 3e9, Events: []Event{
		{Kind: KindEnd, Task: "product", Span: SpanAwait, Start: 1, At: 1e9},
		{Kind: KindTask, Task: "product", At: 1e9, Result: &Task{Key: "k", State: "hit", Awaited: true}},
		{Kind: KindEnd, Task: "consumer", Span: SpanExecute, Start: 1e9, At: 3e9},
		{Kind: KindTask, Task: "consumer", At: 3e9, Result: &Task{Key: "c", State: "executed", Needs: []string{"product"}}},
	}}
	// Both clocks claim the same start, so the consumer saw the product a
	// second before the producer settled it.
	summary := Summarize([]Run{producer, consumer})
	if summary.ClockUncertaintySeconds != 1 || len(summary.Handoffs) != 1 || summary.Handoffs[0].Seconds != 0 {
		t.Fatalf("clock uncertainty %v, handoffs %+v", summary.ClockUncertaintySeconds, summary.Handoffs)
	}
	if summary.RunnerSeconds != 5 || summary.WallSeconds != 3 {
		t.Fatalf("runner %v, wall %v", summary.RunnerSeconds, summary.WallSeconds)
	}
}

func TestTimeAfterLastAction(t *testing.T) {
	run := Run{Header: Header{ID: "local"}, Finished: true, End: 12e9, Events: []Event{
		{Kind: KindEnd, Span: SpanAction, At: 2e9},
		{Kind: KindEnd, Span: SpanPublish, At: 6e9},
		{Kind: KindEnd, Span: SpanAction, At: 7e9},
		{Kind: KindEnd, Span: SpanPublish, Start: 5e9, At: 10e9},
		{Kind: KindEnd, Span: SpanPublish, Start: 8e9, At: 11e9},
	}}
	got := Summarize([]Run{run}).Runs[0].AfterActions
	if got == nil || got.Seconds != 5 || got.Publications != 2 {
		t.Fatalf("after actions: %+v", got)
	}
	run.Finished = false
	if Summarize([]Run{run}).Runs[0].AfterActions != nil {
		t.Fatal("interrupted run claimed a final action")
	}
}

func TestCriticalPathFollowsTheLaterOfLocalWorkAndCommit(t *testing.T) {
	for _, finish := range []int64{4e9, 8e9} {
		// A executes for 2s and publishes until 6s. B starts at 2s.
		// Its own publication takes 1s after both activities complete.
		commit := max(finish, 6e9)
		run := Run{Header: Header{ID: "local"}, Finished: true, End: commit + 1e9, Events: []Event{
			{Kind: KindEnd, Task: "a", Span: SpanExecute, At: 2e9},
			{Kind: KindReady, Task: "a", At: 2e9},
			{Kind: KindEnd, Task: "a", Span: SpanPublish, Start: 2e9, At: 6e9},
			{Kind: KindTask, Task: "a", At: 6e9, Result: &Task{Key: "a", State: "executed"}},
			{Kind: KindEnd, Task: "b", Span: SpanPrerequisites, At: 2e9},
			{Kind: KindEnd, Task: "b", Span: SpanExecute, Start: 2e9, At: finish},
			{Kind: KindEnd, Task: "b", Span: SpanCommitWait, Start: finish, At: commit},
			{Kind: KindEnd, Task: "b", Span: SpanPublish, Start: commit, At: commit + 1e9},
			{Kind: KindTask, Task: "b", At: commit + 1e9, Result: &Task{Key: "b", State: "executed", Needs: []string{"a"}}},
		}}
		got := Summarize([]Run{run})
		want := "a"
		if finish > 6e9 {
			want = "b"
		}
		if got.CriticalSeconds != got.WallSeconds || len(got.Critical) != 3 || got.Critical[1].Task != want {
			t.Fatalf("local finish %d: wall %v critical %v: %+v", finish, got.WallSeconds, got.CriticalSeconds, got.Critical)
		}
	}
}

// B compiles against the module A handed on at 1s, for 2s or 8s, while A
// compiles until 5s. B keeps nothing before A ends, so the later of the two
// decides the end, and the steps add up to the run either way.
func TestCriticalPathRunsThroughAnEarlyOutput(t *testing.T) {
	for _, finish := range []int64{3e9, 9e9} {
		confirmed := max(finish, 5e9)
		run := Run{Header: Header{ID: "local"}, Finished: true, End: confirmed + 1e9, Events: []Event{
			{Kind: KindOffer, Task: "a", At: 1e9},
			{Kind: KindEnd, Task: "a", Span: SpanExecute, At: 5e9},
			{Kind: KindTask, Task: "a", At: 5e9, Result: &Task{Key: "a", State: "executed"}},
			{Kind: KindEnd, Task: "b", Span: SpanPrerequisites, At: 1e9},
			{Kind: KindEnd, Task: "b", Span: SpanExecute, Start: 1e9, At: finish},
			{Kind: KindEnd, Task: "b", Span: SpanConfirm, Start: finish, At: confirmed},
			{Kind: KindEnd, Task: "b", Span: SpanStore, Start: confirmed, At: confirmed + 1e9},
			{Kind: KindTask, Task: "b", At: confirmed + 1e9, Result: &Task{Key: "b", State: "executed", Needs: []string{"a"}, Early: []string{"a"}}},
		}}
		got := Summarize([]Run{run})
		var a float64
		for _, step := range got.Critical {
			if step.Task == "a" {
				a += step.Seconds
			}
		}
		want := 5.0
		if finish > 5e9 {
			want = 1
		}
		if got.CriticalSeconds != got.WallSeconds || a != want {
			t.Fatalf("finish %d: wall %v critical %v, %v of it the producer's, want %v: %+v",
				finish, got.WallSeconds, got.CriticalSeconds, a, want, got.Critical)
		}
	}
}

func TestRegistryTimingsSurviveTheTrace(t *testing.T) {
	directory := t.TempDir()
	recorder, err := Create(directory, Header{ID: "publisher"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	recorder.Begin("a", SpanUpload, Event{}).End(Event{Requests: 3, DispatchWait: 2e9, Transport: 500e6})
	if err := recorder.Finish("passed"); err != nil {
		t.Fatal(err)
	}
	run, err := Load(directory)
	if err != nil {
		t.Fatal(err)
	}
	got := Summarize([]Run{run}).Spans[SpanUpload]
	if got.Requests != 3 || got.DispatchWaitSeconds != 2 || got.TransportSeconds != .5 {
		t.Fatalf("upload: %+v", got)
	}
}

// Repeated trials report each measure's median and range, a tail only from
// enough samples, and what makes them poor samples of one condition.
func TestTrialsReportMedianAndSpread(t *testing.T) {
	trial := func(id string, seconds int64, state string) Run {
		return Run{Header: Header{ID: id, Host: "linux-x86_64", Revision: "r"}, Finished: true, End: seconds * 1e9, Events: []Event{
			{Kind: KindEnd, Task: "a", Span: SpanExecute, Start: 0, At: seconds * 1e9},
			{Kind: KindTask, Task: "a", At: seconds * 1e9, Result: &Task{Key: "k", State: state}},
		}}
	}
	trials := Repeated([]Run{trial("one", 3, "executed"), trial("two", 1, "executed"), trial("three", 2, "executed"), trial("four", 8, "executed")})
	wall := trials.Measures[0]
	if wall.Name != "wall" || wall.Median != 2.5 || wall.Min != 1 || wall.Max != 8 || wall.P95 != nil || len(trials.Differs) != 0 {
		t.Fatalf("wall %+v, differs %v", wall, trials.Differs)
	}
	var many []Run
	for index := range TailSamples {
		many = append(many, trial("run", int64(index+1), "executed"))
	}
	if tail := Repeated(many).Measures[0].P95; tail == nil || *tail != 19 {
		t.Fatalf("the tail of twenty trials: %v", tail)
	}
	if mixed := Repeated([]Run{trial("one", 1, "executed"), trial("two", 1, "cached")}); len(mixed.Differs) != 1 {
		t.Fatalf("trials that settled differently: %v", mixed.Differs)
	}
}

// Recording is cheap beside the work it records.
func BenchmarkSpan(b *testing.B) {
	recorder, err := Create(b.TempDir(), Header{}, nil)
	if err != nil {
		b.Fatal(err)
	}
	for b.Loop() {
		recorder.Begin("framework.BitmeadowUI.release.linux-x86_64", SpanAction, Event{Action: "compile", Class: "compile"}).End(Event{})
	}
}
