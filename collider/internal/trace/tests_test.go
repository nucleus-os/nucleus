package trace

import (
	"testing"
	"time"
)

func TestTestIntervalsPartitionTheExecutable(t *testing.T) {
	run := Run{}
	add := func(at int64, kind, state, name string) {
		e := Event{At: at * int64(time.Second), Kind: kind, Action: "suite", Class: "test", Test: name, State: state}
		if kind == KindBegin || kind == KindEnd {
			e.Span = SpanAction
			e.ID = 1
		}
		run.add(e)
	}
	add(0, KindBegin, "", "")
	add(1, KindTest, "start", "a")
	add(2, KindTest, "case", "seed 1")
	add(3, KindTest, "start", "b")
	add(4, KindDiagnostic, "", "")
	add(5, KindTest, "end", "a")
	add(6, KindTest, "repeat", "b")
	partial := Summarize([]Run{run}).Runs[0]
	if partial.Tests[0].Unclosed != 1 || *partial.FirstDiagnostic != 4 {
		t.Fatal(partial)
	}
	add(7, KindTest, "end", "b")
	add(8, KindDiagnostic, "", "")
	add(9, KindEnd, "", "")
	view := Summarize([]Run{run}).Runs[0]
	got := view.Tests[0]
	if got.Alone["a"] != 2 || got.Alone["b"] != 2 || got.Overlap != 2 || got.Unattributed != 3 ||
		got.Unclosed != 0 || got.Repeats != 1 || got.Cases != 1 || *view.FirstDiagnostic != 4 {
		t.Fatal(view)
	}
}
