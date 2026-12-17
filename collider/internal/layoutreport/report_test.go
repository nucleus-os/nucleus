package layoutreport

import (
	"encoding/csv"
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
	if err := live.compare(io.Discard, "host", summary, raw, nil, scores); err != nil {
		t.Fatal(err)
	}
	row := scores[operation{"tree", "leaf"}]
	if got, err := row.verdict(false); err != nil || got != "faster" {
		t.Fatalf("unexpected result %s: %v", got, err)
	}
	if _, err := scores.csv("host", nil, live); err == nil {
		t.Fatal("accepted a partial scorecard")
	}
}

func TestSolverRankingIgnoresLiveBudgetsAndRemoval(t *testing.T) {
	scores := make(scorecard)
	limits := map[operation]limit{}
	for _, fixture := range []string{"cold", "tree341", "feed32"} {
		limits[operation{fixture, "remove"}] = limit{1, 2}
	}
	for i := range 39 {
		name := fmt.Sprint(i)
		fixture := "siblings"
		refs := []string{"taffy", "taffy-unrounded"}
		if i < 33 {
			refs = append(refs, "starlight", "yoga")
		} else {
			fixture = "tracks"
		}
		candidate := distribution{Fixture: fixture, Operation: name, Engine: logical.engine, Metric: "solve", Count: 40, P50ns: 30, P99ns: 70}
		stats := map[key]distribution{}
		for metric, ns := range map[string]int64{"mutation": 10, "layout": 20, "delivery": 99, "afterDelivery": 5} {
			stats[key{fixture, name, metric, logical.engine}] = distribution{Count: 40, P50ns: ns, P99ns: ns}
		}
		for j, ref := range refs {
			if err := scores.add(candidate, distribution{Engine: ref, P50ns: int64(50 - j)}, "faster", stats); err != nil {
				t.Fatal(err)
			}
		}
	}
	body, err := scores.csv("host", limits, logical)
	if err != nil {
		t.Fatal(err)
	}
	rows, err := csv.NewReader(strings.NewReader(string(body))).ReadAll()
	if err != nil || len(rows) != 43 || len(rows[0]) != 22 {
		t.Fatalf("incomplete solver report: %v, %d rows", err, len(rows))
	}
	for _, row := range rows[1:] {
		if row[2] == "remove" {
			if row[10] != "inapplicable" || row[4] != "" {
				t.Fatalf("ranked removal: %v", row)
			}
			continue
		}
		want := "yoga"
		if row[3] == "grid" {
			want = "taffy-unrounded"
		}
		if row[4] != "30" || row[10] != "faster" || row[11] != want || row[18] != "99" {
			t.Fatalf("lost interval or fastest control: %v", row)
		}
	}
	delete(scores, operation{"tracks", "38"})
	if _, err := scores.csv("host", limits, logical); err == nil {
		t.Fatal("accepted a missing grid solve")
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
