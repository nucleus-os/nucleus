package layoutreport

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestMatchedIntervalsPreserveTrialPairs(t *testing.T) {
	// Launch costs differ widely, but the paired difference is constant.
	a := []int64{10, 246, 781, 5, 34, 67, 22, 156, 43, 888}
	b := slices.Clone(a)
	for i := range b {
		b[i] += 4
	}
	for _, sign := range []int64{-1, 1} {
		delta, low, high := interval(a, b)
		if delta != 4*sign || low != delta || high != delta {
			t.Fatalf("lost pairing: %d [%d,%d]", delta, low, high)
		}
		a, b = b, a
	}
}

func TestRetainedRankingNeedsOnlyViewAndReferenceSamples(t *testing.T) {
	// No standalone solver, second view driver or solve metric is present.
	var stats []distribution
	var samples strings.Builder
	samples.WriteString("host,fixture,launch,order,engine,step,operation,warmup,metric,ns\n")
	for _, engine := range []string{"Retained", "taffy", "taffy-unrounded", "starlight", "yoga"} {
		ns := int64(200)
		if engine == "Retained" {
			ns = 100
		}
		stats = append(stats, distribution{
			Fixture: "tree", Operation: "leaf", Metric: "native", Engine: engine,
			Count: 40, LaunchesPerTrial: 1, MedianOfMediansNS: ns, P50ns: ns, P99ns: ns,
		})
		for trial := range 20 {
			for step := range 2 {
				fmt.Fprintf(&samples, "host,tree,%d,0,%s,%d,leaf,false,native,%d\n", trial, engine, step, ns)
			}
		}
	}
	dir := t.TempDir()
	summary, raw := filepath.Join(dir, "summary"), filepath.Join(dir, "samples")
	data, err := json.Marshal(stats)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(summary, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(raw, []byte(samples.String()), 0600); err != nil {
		t.Fatal(err)
	}
	scores := make(scorecard)
	if err := compare(io.Discard, "host", "Retained", summary, raw, nil, scores); err != nil {
		t.Fatal(err)
	}
	row := scores[operation{"tree", "leaf"}]
	if got, err := row.verdict(false); err != nil || got != "faster" {
		t.Fatalf("unexpected result %s: %v", got, err)
	}
	if _, err := scores.csv("host", nil); err == nil {
		t.Fatal("accepted a partial scorecard")
	}
}

func TestScorecardRequiresEveryApplicableControl(t *testing.T) {
	s := score{vs: map[string]string{"taffy": "faster", "taffy-unrounded": "unresolved"}}
	if _, err := s.verdict(false); err == nil {
		t.Fatal("a partial set of common controls counted")
	}
	if got, err := s.verdict(true); err != nil || got != "unresolved" {
		t.Fatalf("grid: %s %v", got, err)
	}
	s.vs["yoga"] = "slower"
	s.vs["starlight"] = "faster"
	if got, err := s.verdict(false); err != nil || got != "slower" {
		t.Fatalf("loss hidden by an unresolved comparison: %s %v", got, err)
	}
	s.vs["yoga"] = "diagnostic"
	if _, err := s.verdict(false); err == nil {
		t.Fatal("mixed one-shot and ranked trials counted together")
	}
	for ref := range s.vs {
		s.vs[ref] = "diagnostic"
	}
	if got, err := s.verdict(false); err != nil || got != "diagnostic" {
		t.Fatalf("one-shot observations: %s %v", got, err)
	}
}
