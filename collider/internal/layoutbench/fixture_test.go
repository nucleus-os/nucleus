package layoutbench

import (
	"bytes"
	"slices"
	"strings"
	"testing"
)

func TestVerifyReflow(t *testing.T) {
	f := fixture{wrap: true, nodes: []box{{0, 4, 2}, {0, 2, 1}, {0, 2, 1}},
		cycle: []edit{{"leaf", 4, 1, 3}, {"resize", 5, 0, 0}}}
	first := "0 0 4 2  0 0 2 1  2 0 2 1 "
	leaf := "0 0 4 2  0 0 3 1  0 1 2 1 "
	resize := "0 0 5 2  0 0 3 1  3 0 2 1 "
	verify := func(frames string) error {
		return f.verify(strings.NewReader(frames), f.trace(1))
	}
	if err := verify(first + leaf + resize); err != nil {
		t.Fatal(err)
	}
	stale := strings.Replace(leaf, "0 1 2 1", "2 0 2 1", 1)
	if err := verify(first + stale + resize); err == nil || !strings.Contains(err.Error(), "step 1 (leaf) node 2") {
		t.Fatalf("expected stale sibling at the first edit, got %v", err)
	}
	for _, bad := range []string{first + leaf, first + leaf + resize + first} {
		if err := verify(bad); err == nil {
			t.Error("accepted wrong frame count")
		}
	}
}

func TestSamplesSeparateFirstAndWarmup(t *testing.T) {
	f := fixture{name: "row", nodes: []box{{0, 1, 1}}, cycle: []edit{{"clean", 1, 0, 0}}}
	edits := f.trace(warmup + 2)
	data := "42 " + strings.Repeat("999 ", warmup) + "3 1"
	var raw bytes.Buffer
	times := timings{}
	if err := times.record(&raw, "host", f, 0, 0, "engine", edits, []byte(data)); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(times["first"], []int64{42}) || !slices.Equal(times["clean"], []int64{3, 1}) ||
		len(times) != 2 || strings.Count(raw.String(), ",warmup,999\n") != warmup {
		t.Fatalf("unexpected timing groups %v, raw %s", times, raw.String())
	}
	got := summarize(f.name, "engine", "clean", times["clean"])
	if got.Count != 2 || got.P50ns != 1 || got.P95ns != 3 || got.P99ns != 3 || got.MaxNS != 3 {
		t.Fatalf("nearest ranks: %+v", got)
	}
	for _, bad := range []string{data + " 0", "42", "-1" + data, "bad" + data} {
		if err := times.record(&raw, "host", f, 0, 0, "engine", edits, []byte(bad)); err == nil {
			t.Errorf("accepted samples %q", bad)
		}
	}
}

func TestBalancedLaunchOrder(t *testing.T) {
	runners := []runner{{name: "a"}, {name: "b"}, {name: "c"}, {name: "d"}, {name: "e"}}
	counts := map[string][]int{}
	for _, r := range runners {
		counts[r.name] = make([]int, len(runners))
	}
	for trial := range trials {
		for i, r := range trialOrder(runners, trial) {
			counts[r.name][i]++
		}
	}
	for name, positions := range counts {
		for _, n := range positions {
			if n*len(runners) != trials {
				t.Errorf("uneven launch positions for %s: %v", name, positions)
				break
			}
		}
	}
}
