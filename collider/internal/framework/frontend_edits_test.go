package framework_test

import (
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
	"text/tabwriter"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
)

var frontendEdits = flag.String("frontend-edits", "", "rebuild the -frontend selection after each edit whose name matches this expression. Edits sources of this checkout, so run it in a worktree of its own")

// edit is one kind of change to a source. Its text names the trial, so that
// no build can reuse another trial's results.
type edit struct {
	name, source string
	apply        func(source string, trial int) string
}

const (
	viewSource     = "frameworks/ui/Sources/BitmeadowUI/View.swift"
	geometrySource = "frameworks/foundation/Sources/BitmeadowGeometry/Geometry.swift"
	testSource     = "frameworks/ui/Tests/UITests/LayoutSolverTests.swift"
	// Generated from a protocol description and committed.
	headerSource = "bindings/wayland/Sources/WaylandClientC/alpha_modifier_v1-client-protocol.h"
)

func appended(declaration string) func(string, int) string {
	return func(source string, trial int) string {
		return source + fmt.Sprintf("\n"+declaration+"\n", trial)
	}
}

// edits start with none, which must execute nothing. BitmeadowUI is the
// slowest library and near the top of the graph, BitmeadowGeometry a fast one
// that nearly every other library reads.
var edits = []edit{
	{name: "none"},
	{name: "private body, BitmeadowUI", source: viewSource, apply: appended("private func editTrial() -> Int { %d }")},
	// The optimizer drops an unused private function, so only a public one
	// reaches what is made of the library: its links and the SDK's package.
	{name: "public interface, BitmeadowUI", source: viewSource, apply: appended("public func editTrial%d() -> Int { 0 }")},
	{name: "private body, BitmeadowGeometry", source: geometrySource, apply: appended("private func editTrial() -> Int { %d }")},
	{name: "serialized body, BitmeadowGeometry", source: geometrySource, apply: func(source string, trial int) string {
		return strings.Replace(source, "        self.x = x\n", fmt.Sprintf("        self.x = x + %d - %[1]d\n", trial), 1)
	}},
	{name: "public interface, BitmeadowGeometry", source: geometrySource, apply: appended("public func editTrial%d() -> Int { 0 }")},
	{name: "test, UITests", source: testSource, apply: appended("private func editTrial() -> Int { %d }")},
	{name: "generated header, WaylandClientC", source: headerSource, apply: appended("static inline int edit_trial_%d(void) { return 0; }")},
}

// sample is what one build after an edit took.
type sample struct {
	elapsed, cpu time.Duration
	executed     int
}

// TestFrontendEdits measures what a developer waits for: the selection
// rebuilt after an edit, with every other result in place, by the driver
// and by direct frontends. Both must write the same outputs for the edited
// sources, which no store holds. One uncounted trial fills each account's
// module cache.
func TestFrontendEdits(t *testing.T) {
	if *frontendEdits == "" {
		t.Skip("name edits to make to this checkout with -frontend-edits")
	}
	named, err := regexp.Compile(*frontendEdits)
	if err != nil {
		t.Fatal(err)
	}
	edits := slices.DeleteFunc(slices.Clone(edits), func(e edit) bool { return !named.MatchString(e.name) })
	if len(edits) == 0 {
		t.Fatalf("no edit's name matches %s", *frontendEdits)
	}
	c := newComparison(t)
	c.options.Reproduce, c.warm, c.audits = false, true, false
	reference, candidate := &side{name: "driver", account: c.account()}, &side{name: "frontend", account: c.account(), direct: true}
	if *frontendControl {
		candidate.name, candidate.direct = "control", false
	}
	originals := map[string][]byte{}
	for _, edit := range edits {
		if edit.source == "" || originals[edit.source] != nil {
			continue
		}
		if err := exec.Command("git", "-C", c.options.Workspace, "diff", "--quiet", "HEAD", "--", edit.source).Run(); err != nil {
			t.Fatalf("%s has changes: %v", edit.source, err)
		}
		path := filepath.Join(c.options.Workspace, edit.source)
		original, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		originals[edit.source] = original
		t.Cleanup(func() {
			if err := os.WriteFile(path, original, 0o644); err != nil {
				t.Error(err)
			}
		})
	}
	c.build(reference)
	c.build(candidate)
	samples := map[string][2][]sample{}
	for trial := range *frontendTrials + 1 {
		order := []int{0, 1}
		if trial%2 == 0 {
			slices.Reverse(order)
		}
		for _, edit := range edits {
			path, original := filepath.Join(c.options.Workspace, edit.source), originals[edit.source]
			if edit.source != "" {
				edited := edit.apply(string(original), trial+1)
				if edited == string(original) {
					t.Fatalf("%s changed nothing", edit.name)
				}
				if err := os.WriteFile(path, []byte(edited), 0o644); err != nil {
					t.Fatal(err)
				}
			}
			taken := samples[edit.name]
			for _, i := range order {
				side := []*side{reference, candidate}[i]
				c.build(side)
				if trial > 0 {
					taken[i] = append(taken[i], side.last())
				}
			}
			samples[edit.name] = taken
			if edit.source != "" {
				if err := os.WriteFile(path, original, 0o644); err != nil {
					t.Fatal(err)
				}
			}
			c.compare(reference, candidate)
			if ran := reference.last().executed; ran != candidate.last().executed || (edit.source == "") != (ran == 0) {
				t.Errorf("%s: %s executed %d tasks, %s %d", edit.name, reference.name, ran, candidate.name, candidate.last().executed)
			}
			if t.Failed() {
				return
			}
		}
	}
	c.edited(reference, candidate, samples)
}

// last is what side's last build took, from its run's own trace.
func (s *side) last() sample {
	taken := sample{elapsed: time.Duration(s.run.End)}
	for _, m := range s.trials[len(s.trials)-1] {
		taken.cpu += m.cpu
	}
	for _, result := range s.session.Results() {
		if result.State == plan.StateExecuted {
			taken.executed++
		}
	}
	return taken
}

// edited logs the medians after each edit and the paired differences.
func (c *comparison) edited(reference, candidate *side, samples map[string][2][]sample) {
	var text strings.Builder
	table := tabwriter.NewWriter(&text, 0, 0, 2, ' ', 0)
	fmt.Fprintf(table, "edit\texecuted\tmeasure\t%s\t%s\tmedian saved\tmedian apart\trange\t95%% interval\n", reference.name, candidate.name)
	for _, edit := range edits {
		taken := samples[edit.name]
		for _, row := range []struct {
			name  string
			value func(sample) time.Duration
		}{{"elapsed", func(s sample) time.Duration { return s.elapsed }}, {"Swift CPU", func(s sample) time.Duration { return s.cpu }}} {
			var values [2][]float64
			var saved, apart []float64
			for i := range taken[0] {
				before, after := row.value(taken[0][i]).Seconds(), row.value(taken[1][i]).Seconds()
				values[0], values[1] = append(values[0], before), append(values[1], after)
				saved, apart = append(saved, before-after), append(apart, max(before-after, after-before))
			}
			if len(saved) == 0 {
				continue
			}
			sorted, interval := slices.Sorted(slices.Values(saved)), "unbounded"
			if low, bounded := signInterval(len(saved)); bounded {
				interval = fmt.Sprintf("%.2f to %.2f", sorted[low], sorted[len(sorted)-1-low])
			}
			fmt.Fprintf(table, "%s\t%d\t%s\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f to %.2f\t%s\n", edit.name, taken[0][0].executed, row.name,
				median(values[0]), median(values[1]), median(saved), median(apart), sorted[0], sorted[len(sorted)-1], interval)
		}
	}
	table.Flush()
	c.Logf("%d pairs, seconds. With -frontend-control the median apart is the noise of a pair:\n%s", *frontendTrials, text.String())
}
