package layoutbench

import (
	"bytes"
	"slices"
	"strings"
	"testing"
)

func TestVerifyReflow(t *testing.T) {
	f := fixture{wrap: true, initial: []edit{{label: "mount", viewport: 4}}, nodes: []box{{0, 4, 2, row}, {0, 2, 1, item}, {0, 2, 1, item}},
		cycle: []edit{{label: "leaf", viewport: 4, changes: []change{{1, 3, 1}}}, {label: "resize", viewport: 5}}}
	first := "3 0 0 4 2  0 0 2 1  2 0 2 1 "
	leaf := "3 0 0 4 2  0 0 3 1  0 1 2 1 "
	resize := "3 0 0 5 2  0 0 3 1  3 0 2 1 "
	verify := func(frames string) error {
		return f.verify(strings.NewReader(frames), f.trace(0, 1))
	}
	if err := verify(first + leaf + resize + "0"); err != nil {
		t.Fatal(err)
	}
	stale := strings.Replace(leaf, "0 1 2 1", "2 0 2 1", 1)
	if err := verify(first + stale + resize + "0"); err == nil || !strings.Contains(err.Error(), "step 1 (leaf) node 2") {
		t.Fatalf("expected stale sibling at the first edit, got %v", err)
	}
	for _, bad := range []string{first + leaf, first + leaf + resize, first + leaf + resize + first, first + leaf + resize + "0 " + first} {
		if err := verify(bad); err == nil {
			t.Error("accepted wrong frame count")
		}
	}
}

func TestRemountResetsRows(t *testing.T) {
	f := fixture{nodes: []box{{0, 5, 8, column}, {0, 5, 2, row}, {0, 5, 3, row}},
		cycle: []edit{{label: "mount", viewport: 5}, {label: "row", viewport: 5, changes: []change{{1, 5, 4}}}, {label: "remove"}}}
	first := "3 0 0 5 8  0 0 5 2  0 2 5 3 "
	next := "3 0 0 5 8  0 0 5 4  0 4 5 3 "
	cycle := first + next + "0 "
	if err := f.verify(strings.NewReader(cycle+cycle), f.trace(0, 2)); err != nil {
		t.Fatal(err)
	}
	if err := f.verify(strings.NewReader(cycle+next+next+"0"), f.trace(0, 2)); err == nil {
		t.Fatal("accepted stale height after remount")
	}
}

func TestFeedUpdatesOneThenEveryRow(t *testing.T) {
	f := feed()
	nodes := slices.Clone(f.nodes)
	for _, e := range f.trace(0, 1) {
		if e.label == "mount" || e.label == "remove" {
			continue
		}
		rows := map[int]bool{}
		for _, c := range e.changes {
			n := &nodes[c.index]
			if n.width == c.width && n.height == c.height {
				t.Fatalf("unchanged input at %s node %d", e.label, c.index)
			}
			n.width, n.height = c.width, c.height
			if n.kind == measured {
				r := nodes[n.parent].parent
				rows[r] = true
			}
		}
		expected := 1
		if e.label == "all" {
			expected = 32
		}
		if len(rows) != expected {
			t.Fatalf("%s invalidated %d measured rows, want %d", e.label, len(rows), expected)
		}
	}
}

func TestTreeFirstEditPrecedesWarmup(t *testing.T) {
	for _, f := range workloads() {
		if f.name != "tree" {
			continue
		}
		edits := f.trace(1, 1)
		if len(f.nodes) != 5461 || edits[0].label != "mount" || edits[1].warmup || edits[1].label != "first-leaf" || !edits[2].warmup {
			t.Fatal("expected a fresh 5,461-node tree and a first leaf update before warmup")
		}
		width := f.nodes[len(f.nodes)-1].width
		for _, e := range edits {
			for _, c := range e.changes {
				if c.index != len(f.nodes)-1 || c.width == width {
					t.Fatalf("invalid leaf edit %v", c)
				}
				width = c.width
			}
		}
		return
	}
	t.Fatal("missing large tree")
}

func TestSamplesSeparatePhasesAndWarmup(t *testing.T) {
	f := fixture{name: "row", initial: []edit{{label: "mount", viewport: 1}}, nodes: []box{{0, 1, 1, row}}, cycle: []edit{{label: "clean", viewport: 1}}}
	edits := f.trace(1, 2)
	data := "20 5 10 7  0 0 999 0  0 2 1 2  0 0 1 1  0 0 4 0"
	var raw bytes.Buffer
	times := timings{}
	if err := times.record(&raw, "host", f, 0, 0, "engine", edits, []byte(data)); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(times[series{"mount", "native"}][0], []int64{42}) ||
		!slices.Equal(times[series{"clean", "solve"}][0], []int64{3, 1}) ||
		!slices.Equal(times[series{"clean", "mutation"}][0], []int64{2, 0}) ||
		!slices.Equal(times[series{"clean", "layout"}][0], []int64{1, 1}) ||
		!slices.Equal(times[series{"clean", "native"}][0], []int64{5, 2}) ||
		!slices.Equal(times[series{"remove", "native"}][0], []int64{4}) ||
		len(times) != 12 || strings.Count(raw.String(), ",clean,true,solve,999\n") != 1 {
		t.Fatalf("unexpected timing groups %v, raw %s", times, raw.String())
	}
	key := series{"clean", "solve"}
	got := summarize(f.name, "engine", key, times[key])
	if got.Count != 2 || got.P50ns != 1 || got.P95ns != 3 || got.P99ns != 3 || got.MaxNS != 3 || got.MedianOfMediansNS != 2 {
		t.Fatalf("nearest ranks: %+v", got)
	}
	for _, bad := range []string{data + " 0", "42", "-1" + data, "bad" + data, data[:len(data)-1] + "3"} {
		if err := times.record(&raw, "host", f, 0, 0, "engine", edits, []byte(bad)); err == nil {
			t.Errorf("accepted samples %q", bad)
		}
	}
}

func TestPerLaunchMedians(t *testing.T) {
	got := summarize("feed", "engine", series{"mount", "native"}, [][]int64{{1, 1, 1}, {2, 100, 101}, {3, 5, 6}})
	if got.P50ns != 3 || got.MedianOfMediansNS != 5 {
		t.Fatalf("unexpected aggregation %+v", got)
	}
}

func TestFirstDivergence(t *testing.T) {
	f := fixture{nodes: []box{{0, 8, 4, row}, {0, 2, 2, measured}, {0, 2, 2, item}},
		cycle: []edit{{label: "mount", viewport: 8}, {label: "text", viewport: 8, changes: []change{{1, 4, 2}}}, {label: "remove"}}}
	mount := "3 0 0 8 4  0 0 2 2  2 0 2 2 "
	update := "3 0 0 8 4  0 0 4 2  4 0 2 2 "
	trace := f.trace(0, 1)
	if err := f.verify(strings.NewReader(mount+update+"0"), trace); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct{ fault, output, want string }{
		{"column default", strings.Replace(mount, "2 0 2 2", "0 2 2 2", 1) + update, "step 0 (mount) node 2"},
		{"stale measurement", mount + mount, "step 1 (text) node 1"},
		{"missed sibling callback", mount + strings.Replace(update, "4 0 2 2", "2 0 2 2", 1), "step 1 (text) node 2"},
	} {
		if err := f.verify(strings.NewReader(tc.output+"0"), trace); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: expected %s, got %v", tc.fault, tc.want, err)
		}
	}
}

func TestMemoryReplay(t *testing.T) {
	f := fixture{name: "measured", nodes: []box{{0, 1, 1, measured}}, cycle: []edit{{label: "mount"}, {label: "remove"}}}
	check := func(data string) (string, error) {
		var out bytes.Buffer
		err := recordMemory(&out, "host", f, "driver", f.trace(0, 1), []byte(data))
		return out.String(), err
	}
	good := "0 0 100 500  8 3 200 600  1 0 90 600"
	if got, err := check(good); err != nil || got != "host,measured,driver,-1,baseline,false,0,0,100,0,500\nhost,measured,driver,0,mount,false,8,3,200,100,600\nhost,measured,driver,1,remove,false,1,0,90,-10,600\n" {
		t.Fatalf("bad baseline or per-step delta: %s (%v)", got, err)
	}
	for _, bad := range []string{
		good + " 1", "0 0 100 500", "1" + good, strings.Replace(good, "8 3", "0 3", 1),
		strings.Replace(good, "8 3", "8 0", 1), strings.Replace(good, "90 600", "90 500", 1),
		strings.Replace(good, "8 3", "8 -3", 1),
	} {
		if _, err := check(bad); err == nil {
			t.Errorf("accepted broken memory observation %q", bad)
		}
	}
}

func TestSameBuildNoisePreservesPairs(t *testing.T) {
	key := series{"leaf", "solve"}
	// Sorting the medians before pairing would hide the 25% regression.
	batches := [][]int64{{200}, {180}, {80, 1, 1000}, {100}, {400}, {440}}
	got := summarize("tree", "driver", key, batches)
	if got.Pairs != 3 || got.RelativePairs != 3 || got.NoiseNS != 40 || got.NoiseFraction == nil || *got.NoiseFraction != 0.25 {
		t.Fatalf("unexpected paired allowances %+v", got)
	}
	zero := summarize("tree", "driver", key, [][]int64{{0}, {10}, {20}, {5}})
	if zero.RelativePairs != 1 || zero.NoiseFraction != nil || zero.NoiseNS != 10 {
		t.Fatalf("invalid sub-clock comparison %+v", zero)
	}
	lower := summarize("tree", "driver", key, [][]int64{{3}, {2}})
	if lower.NoiseNS != 0 || lower.NoiseFraction == nil || *lower.NoiseFraction != 0 {
		t.Fatalf("negative allowance %+v", lower)
	}
}

func TestGridParticipants(t *testing.T) {
	all := []runner{{name: "taffy"}, {name: "taffy-unrounded"}, {name: "starlight"}, {name: "yoga"}, {name: "FlexView"}}
	grid := participants(tracks(), all)
	if len(grid) != 3 || grid[0].name != "taffy" || grid[1].name != "taffy-unrounded" || grid[2].name != "GridView" {
		t.Fatalf("unexpected grid drivers %v", grid)
	}
	if flex := participants(bar(), all); len(flex) != 5 || flex[4].name != "FlexView" {
		t.Fatalf("grid changed subsequent flex replay %v", flex)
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
