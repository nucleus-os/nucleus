package cijobs

import (
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cirun"
)

// An attempt is complete only when every job succeeded or had nothing to do.
// A job no machine took is told from one that failed, and neither leaves the
// attempt complete.
func TestAnOutcomeTellsFailuresFromMissingMachines(t *testing.T) {
	// The job that asks is running and the one after it waits.
	green := []cirun.Conclusion{
		{Name: "plan", Result: "success"}, {Name: "linux-x86_64-tests", Result: "success"}, {Name: "deliver", Result: "skipped"},
		{Name: "verdict", Result: "in_progress"}, {Name: "join", Result: "queued"},
	}

	complete := Conclude(green)
	if !complete.Complete || len(complete.Unsuccessful) != 0 || len(complete.Jobs) != 3 {
		t.Fatalf("a green attempt is %+v", complete)
	}
	var report strings.Builder
	complete.Revision, complete.Attempt = strings.Repeat("a", 40), 2
	complete.Report(&report)
	if !strings.Contains(report.String(), "## Hosted verification of aaaaaaaaaaaa, attempt 2") ||
		!strings.Contains(report.String(), "Complete: every job succeeded.") ||
		!strings.Contains(report.String(), "| deliver | skipped |") || strings.Contains(report.String(), "| verdict |") {
		t.Fatalf("the complete report:\n%s", report.String())
	}

	red := []cirun.Conclusion{
		{Name: "plan", Result: "success"}, {Name: "linux-x86_64-tests", Result: "failure"}, {Name: "hygiene", Result: "cancelled"},
		{Name: "macos-arm64", Result: cirun.Unstarted}, {Name: "verdict", Result: "in_progress"},
	}
	failed := Conclude(red)
	if failed.Complete || !slices.Equal(failed.Unsuccessful, []string{"linux-x86_64-tests", "hygiene"}) || !slices.Equal(failed.Unstarted, []string{"macos-arm64"}) {
		t.Fatalf("an attempt with failures and no Mac is %+v", failed)
	}
	report.Reset()
	failed.Report(&report)
	for _, want := range []string{
		"- unsuccessful: linux-x86_64-tests\n", "- unsuccessful: hygiene\n",
		"- no machine: macos-arm64 never started", "| linux-x86_64-tests | failure |",
	} {
		if !strings.Contains(report.String(), want) {
			t.Errorf("the report lacks %q:\n%s", want, report.String())
		}
	}

	waited := Conclude(append(slices.Clone(green), cirun.Conclusion{Name: "macos-arm64", Result: cirun.Unstarted}))
	if waited.Complete || len(waited.Unsuccessful) != 0 || !slices.Equal(waited.Unstarted, []string{"macos-arm64"}) {
		t.Fatalf("an attempt without a machine is %+v", waited)
	}
}
