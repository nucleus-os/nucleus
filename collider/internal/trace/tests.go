package trace

import (
	"cmp"
	"fmt"
	"io"
	"slices"
)

// TestWindow partitions one executable's elapsed time by how many test
// functions the runner reported open. Multiple functions can share one actor.
type TestWindow struct {
	Devices      int                `json:"devices,omitempty"`
	Warmups      int                `json:"warmups,omitempty"`
	Startup      float64            `json:"startupSeconds,omitempty"`
	Shutdown     float64            `json:"shutdownSeconds,omitempty"`
	Action       string             `json:"action"`
	Alone        map[string]float64 `json:"aloneSeconds,omitempty"`
	Overlap      float64            `json:"overlapSeconds"`
	Unattributed float64            `json:"unattributedSeconds"`
	Cases        int                `json:"cases,omitempty"`
	Repeats      int                `json:"repetitions,omitempty"`
	Unclosed     int                `json:"unclosed,omitempty"`
}

type window struct {
	started, ended int64
	TestWindow
	last   int64
	active map[string]int
}

func (w *window) advance(at int64) {
	elapsed := seconds(max(0, at-w.last))
	w.last = max(w.last, at)
	switch len(w.active) {
	case 0:
		w.Unattributed += elapsed
	case 1:
		for name, count := range w.active {
			if count == 1 {
				w.Alone[name] += elapsed
			} else {
				w.Overlap += elapsed
			}
		}
	default:
		w.Overlap += elapsed
	}
}

func testWindows(run Run) []TestWindow {
	open := map[string]*window{}
	var result []TestWindow
	finish := func(w *window, at int64) {
		w.advance(at)
		if w.ended != 0 {
			w.Shutdown = seconds(max(0, at-w.ended))
		}
		for _, count := range w.active {
			w.Unclosed += count
		}
		result = append(result, w.TestWindow)
		delete(open, w.Action)
	}
	for _, e := range run.Events {
		if e.Class != "test" {
			continue
		}
		if e.Span == SpanAction && e.Kind == KindBegin {
			open[e.Action] = &window{TestWindow: TestWindow{Action: e.Action, Alone: map[string]float64{}},
				started: e.At, last: e.At, active: map[string]int{}}
			continue
		}
		w := open[e.Action]
		if w == nil {
			continue
		}
		if e.Span == SpanAction && e.Kind == KindEnd {
			finish(w, e.At)
		} else if e.Kind == KindTest {
			w.advance(e.At)
			switch e.State {
			case "device":
				w.Devices++
			case "warmup":
				w.Warmups++
			case "runner-start":
				w.Startup = seconds(e.At - w.started)
			case "runner-end":
				w.ended = e.At
			case "start":
				w.active[e.Test]++
			case "end":
				if w.active[e.Test] <= 1 {
					delete(w.active, e.Test)
				} else {
					w.active[e.Test]--
				}
			case "case":
				w.Cases++
			case "repeat":
				w.Repeats++
			}
		}
	}
	for _, name := range sortedKeys(open) {
		finish(open[name], run.End)
	}
	return result
}

func (test TestWindow) write(out io.Writer) {
	fmt.Fprintf(out, "test %s\t%d argument sets\t%d repeats\t%d unclosed\n", test.Action, test.Cases, test.Repeats, test.Unclosed)
	fmt.Fprintf(out, "  overlapping tests\t%s\tunattributed\t%s\n", duration(test.Overlap), duration(test.Unattributed))
	if test.Devices+test.Warmups > 0 {
		fmt.Fprintf(out, "  initialization\t%d device selections\t%d pipeline warm-ups\n", test.Devices, test.Warmups)
	}
	names := sortedKeys(test.Alone)
	slices.SortStableFunc(names, func(a, b string) int {
		return cmp.Compare(test.Alone[b], test.Alone[a])
	})
	for _, name := range names[:min(3, len(names))] {
		fmt.Fprintf(out, "  only test open\t%s\t%q\n", duration(test.Alone[name]), name)
	}
}
