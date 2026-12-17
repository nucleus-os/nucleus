package main

import (
	"maps"
	"slices"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
)

// A release waits for a job that is still running and for one the attempt
// has yet to create, and for no job that has ended, however it ended.
func TestAJudgementAwaitsJobsThatHaveNotEnded(t *testing.T) {
	jobs := []cirun.Conclusion{
		{Name: "linux-x86_64", Result: "success"}, {Name: "linux-x86_64-tests", Result: "failure"},
		{Name: "macos-arm64", Result: "in_progress"}, {Name: "reproduce-linux-x86_64", Result: "skipped"},
		{Name: "collider (xcode-27)", Result: "queued"},
	}
	for _, trial := range []struct {
		awaited, pending []string
	}{
		{nil, nil},
		{[]string{"linux-x86_64", "linux-x86_64-tests", "reproduce-linux-x86_64"}, nil},
		{[]string{"linux-x86_64", "macos-arm64"}, []string{"macos-arm64"}},
		// The Mac's reproduction is created once its product job has ended.
		{[]string{"macos-arm64", "reproduce-macos-arm64"}, []string{"macos-arm64", "reproduce-macos-arm64"}},
		{[]string{"collider (xcode-27)"}, []string{"collider (xcode-27)"}},
	} {
		if pending := pendingJobs(jobs, trial.awaited); !slices.Equal(pending, trial.pending) {
			t.Errorf("awaiting %v leaves %v pending, want %v", trial.awaited, pending, trial.pending)
		}
	}
}

// The step that judges one release hands the publisher the record and the
// digest of exactly what the release's own task wrote.
func TestAQualifiedReleaseNamesItsRecordAndPackage(t *testing.T) {
	qualifiedPackage := cijobs.Verdict{
		Release: "sdk.package.linux", Record: "sha256:record",
		Qualification: &cijobs.Qualification{Release: "sdk.package.linux", Inputs: []cijobs.Evidence{
			{Task: "sdk.slice.linux", Outputs: map[string]string{"package": "sha256:slice"}},
			{Task: "sdk.package.linux", Outputs: map[string]string{"release": "sha256:package"}},
		}},
	}
	unqualified := cijobs.Verdict{Release: "sdk.package.macos", Missing: []string{"gate collider (xcode-27) ended as failure"}}
	for _, trial := range []struct {
		verdicts []cijobs.Verdict
		single   bool
		want     map[string]string
	}{
		{[]cijobs.Verdict{qualifiedPackage}, true, map[string]string{"qualified": "sdk.package.linux", "record": "sha256:record", "package": "sha256:package"}},
		{[]cijobs.Verdict{unqualified}, true, map[string]string{"qualified": ""}},
		{[]cijobs.Verdict{qualifiedPackage, unqualified}, false, map[string]string{"qualified": "sdk.package.linux"}},
	} {
		if got := qualifiedOutputs(trial.verdicts, trial.single); !maps.Equal(got, trial.want) {
			t.Errorf("the outputs are %v, want %v", got, trial.want)
		}
	}
}
