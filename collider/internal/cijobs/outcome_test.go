package cijobs

import (
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cirun"
)

// An attempt is complete only when its plan left nothing out and every job
// succeeded or had nothing to do. A suspension never hides a failed job, and
// a run with every job green is still partial while anything is suspended.
func TestAnOutcomeKeepsSuspensionsAndFailuresApart(t *testing.T) {
	green := []cirun.Conclusion{{Name: "plan", Result: "success"}, {Name: "linux-x86_64-tests", Result: "success"}, {Name: "deliver", Result: "skipped"}, {Name: "outcome", Result: "in_progress"}}
	full := Coverage{Selected: 9}
	released := []Release{{Name: "sdk.release"}}

	complete := Conclude(full, released, green, "outcome")
	if !complete.Complete || len(complete.Unsuccessful) != 0 || len(complete.Jobs) != 3 || len(complete.Held) != 0 {
		t.Fatalf("a full, green attempt is %+v", complete)
	}
	var report strings.Builder
	complete.Revision, complete.Attempt = strings.Repeat("a", 40), 2
	complete.Report(&report)
	if !strings.Contains(report.String(), "## Hosted verification of aaaaaaaaaaaa, attempt 2") ||
		!strings.Contains(report.String(), "Complete: all 9 hosted tasks were selected and every job succeeded.") ||
		!strings.Contains(report.String(), "| deliver | skipped |") || strings.Contains(report.String(), "| outcome |") {
		t.Fatalf("the complete report:\n%s", report.String())
	}

	// The recording job itself has not ended; any other unfinished job has.
	if unfinished := Conclude(full, released, green, "another"); unfinished.Complete || !slices.Equal(unfinished.Unsuccessful, []string{"outcome"}) {
		t.Fatalf("an attempt with a job still running is %+v", unfinished)
	}

	paused := Suspension{Role: "macos-arm64", Owner: "an owner", Reason: "a reason", Resume: "a condition"}
	partial := Coverage{
		Suspensions: []Suspension{paused}, Selected: 6,
		Suspended: []Root{{Task: "tests.macos", State: Suspended, Reason: paused.Statement()}, {Task: "release", State: Suspended, Reason: paused.Statement()}},
		Blocked:   []Root{{Task: "tests.linux", State: Blocked, Path: []string{"tests.linux", "generate"}, Reason: "the store lacks generate"}},
	}
	held := []Release{{Name: "sdk.release", Held: paused.Statement()}}
	suspended := Conclude(partial, held, green, "outcome")
	if suspended.Complete || len(suspended.Unsuccessful) != 0 || suspended.Suspended != 2 || suspended.Blocked != 1 ||
		len(suspended.Held) != 1 || suspended.Held[0].Name != "sdk.release" {
		t.Fatalf("a green attempt under a suspension is %+v", suspended)
	}

	red := []cirun.Conclusion{{Name: "plan", Result: "success"}, {Name: "linux-x86_64-tests", Result: "failure"}, {Name: "hygiene", Result: "cancelled"}, {Name: "outcome", Result: "in_progress"}}
	failed := Conclude(partial, held, red, "outcome")
	if failed.Complete || !slices.Equal(failed.Unsuccessful, []string{"linux-x86_64-tests", "hygiene"}) {
		t.Fatalf("a failed job under a suspension is %+v", failed)
	}
	report.Reset()
	failed.Report(&report)
	for _, want := range []string{
		"**Partial coverage.** 6 of 9 hosted tasks were selected; 2 were suspended and 1 blocked.",
		"- the macos-arm64 role is suspended: a reason. Owner: an owner. Resumes when: a condition\n",
		"- held: sdk.release was not published. the macos-arm64 role is suspended: a reason\n",
		"- unsuccessful: linux-x86_64-tests\n", "- unsuccessful: hygiene\n",
		"| linux-x86_64-tests | failure |",
	} {
		if !strings.Contains(report.String(), want) {
			t.Errorf("the report lacks %q:\n%s", want, report.String())
		}
	}
	// A job no machine took is no failure, and leaves the attempt incomplete.
	waited := Conclude(full, released, append(slices.Clone(green), cirun.Conclusion{Name: "macos-arm64", Result: cirun.Unstarted}), "outcome")
	report.Reset()
	waited.Report(&report)
	if waited.Complete || len(waited.Unsuccessful) != 0 || !slices.Equal(waited.Unstarted, []string{"macos-arm64"}) ||
		!strings.Contains(report.String(), "- no machine: macos-arm64 never started") {
		t.Fatalf("an attempt without a machine is %+v:\n%s", waited, report.String())
	}
	if only := Conclude(full, released, red, "outcome"); only.Complete || len(only.Suspensions) != 0 {
		t.Fatalf("a failed job with nothing suspended is %+v", only)
	}
}
