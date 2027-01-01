package main

import (
	"strings"
	"testing"
)

// A push records what it tested and a dispatch of the qualification workflow
// what it qualified. Neither runs as the other, or as anything else.
func TestAProtectedRunIsItsOwnWorkflowOnMain(t *testing.T) {
	const workflows = "bitmeadowhq/bitmeadow/.github/workflows/"
	for run, others := range map[protectedRun][]string{
		testingPush:        {"qualify.yml", "reproduce.yml", "deliver.yml"},
		qualifyingDispatch: {"ci.yml", "reproduce.yml", "deliver.yml"},
	} {
		t.Run(run.workflow, func(t *testing.T) {
			t.Setenv("GITHUB_REPOSITORY", "bitmeadowhq/bitmeadow")
			t.Setenv("GITHUB_REF", "refs/heads/main")
			t.Setenv("GITHUB_WORKFLOW_REF", workflows+run.workflow+"@refs/heads/main")
			t.Setenv("GITHUB_EVENT_NAME", run.event)
			t.Setenv("GITHUB_SHA", strings.Repeat("a", 40))
			if err := run.require(); err != nil {
				t.Fatal(err)
			}
			refuse := func(name, value string) {
				t.Run(name+"="+value, func(t *testing.T) {
					t.Setenv(name, value)
					if run.require() == nil {
						t.Error("accepted")
					}
				})
			}
			for _, other := range others {
				refuse("GITHUB_WORKFLOW_REF", workflows+other+"@refs/heads/main")
			}
			refuse("GITHUB_WORKFLOW_REF", workflows+run.workflow+"@refs/heads/topic")
			refuse("GITHUB_REPOSITORY", "fork/bitmeadow")
			refuse("GITHUB_REF", "refs/heads/topic")
			refuse("GITHUB_EVENT_NAME", "pull_request")
			refuse("GITHUB_SHA", "main")
		})
	}
}
