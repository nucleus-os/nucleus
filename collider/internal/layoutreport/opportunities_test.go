package layoutreport

import (
	"slices"
	"strings"
	"testing"
)

func TestProjectedIntervalsKeepLaunchAndStep(t *testing.T) {
	total := observations{{0, 1}: 100, {1, 1}: 30, {2, 1}: 90, {3, 1}: 35, {0, 2}: 56}
	stage := observations{{0, 1}: 99, {1, 1}: 2, {2, 1}: 60, {3, 1}: 7, {0, 2}: 31}
	got, err := project(total, stage, 2)
	if err != nil || got.p50 != 28 || got.p99 != 30 || len(got.trials) != 2 || got.trials[0] != 25 || got.trials[1] != 29 {
		t.Fatalf("mismatched residuals: %+v %v", got, err)
	}
	stage[observation{2, 1}] = 91
	if _, err := project(total, stage, 2); err == nil {
		t.Fatal("accepted overlapping costs")
	}
	delete(stage, observation{2, 1})
	stage[observation{3, 3}] = 0
	if _, err := project(total, stage, 2); err == nil {
		t.Fatal("paired unrelated observations")
	}
}

func TestOperationJoinKeepsSharedCostsAndEveryBlocker(t *testing.T) {
	id := rowID{"views", "tracks", "resize"}
	card := fields{"combined": "slower", "group": "grid", "taffy": "faster", "taffy-unrounded": "slower", "p50NS": "110", "p99NS": "120"}
	pairs := func() map[string]fields {
		return map[string]fields{
			"taffy":           {"engine": "Retained", "metric": "native", "classification": "faster", "p50NS": "110", "referenceP50NS": "130", "thresholdNS": "5", "upper95NS": "-20"},
			"taffy-unrounded": {"engine": "Retained", "metric": "native", "classification": "slower", "p50NS": "110", "referenceP50NS": "100", "thresholdNS": "5", "upper95NS": "10"},
		}
	}
	a := analysis{host: "linux", run: "B"}
	row, detail, err := a.operation(id, card, fields{"classification": "faster"}, pairs())
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(row[16:20], []string{"taffy-unrounded", "100", "taffy-unrounded", "16"}) || row[10] != "false" || row[26] != "unmeasured" || len(detail) != 2 || detail[0][13] != "" {
		t.Fatal(row, detail)
	}
	partial := pairs()
	delete(partial, "taffy")
	if _, _, err := a.operation(id, card, nil, partial); err == nil {
		t.Fatal("accepted missing provider")
	}
}

func TestProjectionUsesStrictPairedBound(t *testing.T) {
	residual := projection{trials: make([]int64, 10)}
	control := projection{trials: make([]int64, 10)}
	for i := range 10 {
		residual.trials[i] = int64(i * 100)
		control.trials[i] = residual.trials[i] + 7
	}
	for _, threshold := range []int64{6, 7} {
		_, clears, err := residual.compare(control, threshold)
		if err != nil || clears != (threshold == 6) {
			t.Fatal(threshold, clears, err)
		}
	}
}

func TestOpportunityRepeatIdentity(t *testing.T) {
	const header = "host,run,signature,series,fixture,operation,group,classification\n"
	const first = "linux,A,abc,retained,bar,insert,common,faster\n"
	const second = "linux,A,abc,solve,bar,insert,common,slower\n"
	rows, err := previous([]byte(header+second+first), "linux", "B", "abc")
	if err != nil || rows[rowID{"retained", "bar", "insert"}]["classification"] != "faster" || rows[rowID{"solve", "bar", "insert"}]["classification"] != "slower" {
		t.Fatal(rows, err)
	}
	for _, bad := range []string{first + first, strings.Replace(first, ",A,", ",B,", 1), strings.Replace(first, "abc", "other", 1), first + strings.Replace(second, ",A,", ",C,", 1)} {
		if _, err := previous([]byte(header+bad), "linux", "B", "abc"); err == nil {
			t.Fatalf("accepted %s", bad)
		}
	}
}

func TestOpportunityStrictThresholdAndIntersection(t *testing.T) {
	if requiredSaving(-10, 10) != 1 || requiredSaving(-11, 10) != 0 || requiredSaving(6, 10) != 17 {
		t.Fatal("incorrect threshold sensitivity")
	}
	var wins int
	for i, old := range []string{"faster", "slower", "faster"} {
		verdict := []string{"slower", "faster", "faster"}[i]
		if repeatedWin(fields{"classification": old}, verdict) == "true" {
			wins++
		}
	}
	if wins != 1 || repeatedWin(nil, "faster") != "" {
		t.Fatal("unmatched wins counted")
	}
}

func TestOpportunityDoesNotProjectSharedOrBlockedSavings(t *testing.T) {
	stages := []string{"layout", "mutation"}
	if got := omissions("slower", stages, map[string]bool{"mutation": true}); got != "layout" {
		t.Fatal(got)
	}
	if got := omissions("unresolved", stages, map[string]bool{"layout": true, "mutation": true}); got != "insufficient" {
		t.Fatal(got)
	}
	if got := omissions("slower", []string{""}, nil); got != "unmeasured" {
		t.Fatal(got)
	}
	if got := omissions("faster", stages, nil); got != "" {
		t.Fatal(got)
	}
}
