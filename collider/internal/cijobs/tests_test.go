package cijobs

import (
	"slices"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
)

// The gate passes on the check's own success or on the record, and on
// neither while something this revision needs was not run.
func TestTheGateNeedsEveryOutstandingPackage(t *testing.T) {
	const gate = "windows (collider tests)"
	planned := NewTests([]string{"cmd/collider", "internal/plan"}, "^(TestPortable)$", []string{"collider"})
	for _, test := range []struct {
		name        string
		result      string
		outstanding []string
		planned     Tests
		want        string
		ran         bool
	}{
		{"it ran what was outstanding", "success", []string{"internal/plan"}, planned, "success", true},
		{"it ran and an earlier attempt recorded it", "success", nil, planned, "success", true},
		{"it ran less than this revision needs", "success", []string{"internal/plan", "internal/skia"}, planned, Incomplete, false},
		{"it succeeded and the plan gave it nothing", "success", []string{"internal/plan"}, Tests{}, Incomplete, false},
		{"it failed", "failure", []string{"internal/plan"}, planned, "failure", false},
		{"it failed though a record covers it", "failure", nil, planned, "failure", false},
		{"it found no machine", cirun.Unstarted, []string{"internal/plan"}, planned, cirun.Unstarted, false},
		{"nothing was outstanding, so it was skipped", "skipped", nil, Tests{}, "success", false},
		{"it was skipped with something outstanding", "skipped", []string{"internal/plan"}, planned, "skipped", false},
		{"nothing was outstanding, and no job names it", "", nil, Tests{}, "success", false},
		{"something was outstanding, and no job names it", "", []string{"internal/plan"}, planned, "", false},
	} {
		t.Run(test.name, func(t *testing.T) {
			jobs := []cirun.Conclusion{{Name: "hygiene", Result: "success"}}
			if test.result != "" {
				jobs = append(jobs, cirun.Conclusion{Name: gate, Result: test.result})
			}
			before := slices.Clone(jobs)
			judged, ran := Tested(jobs, gate, test.outstanding, test.planned)
			got := ""
			for _, job := range judged {
				if job.Name == gate {
					got = job.Result
				}
			}
			if got != test.want || ran != test.ran {
				t.Errorf("the gate ends as %q and ran is %t, want %q and %t", got, ran, test.want, test.ran)
			}
			if !slices.Equal(jobs, before) {
				t.Error("the attempt's own jobs changed")
			}
		})
	}
}
