package main

import (
	"strings"
	"testing"
)

func TestQualificationIdentity(t *testing.T) {
	t.Setenv("GITHUB_REPOSITORY", "nucleus-os/nucleus")
	t.Setenv("GITHUB_REF", "refs/heads/main")
	t.Setenv("GITHUB_WORKFLOW_REF", "nucleus-os/nucleus/.github/workflows/ci.yml@refs/heads/main")
	t.Setenv("GITHUB_EVENT_NAME", "workflow_dispatch")
	t.Setenv("GITHUB_SHA", strings.Repeat("a", 40))
	if err := verificationIdentity("workflow_dispatch"); err != nil {
		t.Fatal(err)
	}
	for key, value := range map[string]string{
		"GITHUB_REPOSITORY":   "fork/nucleus",
		"GITHUB_REF":          "refs/heads/topic",
		"GITHUB_WORKFLOW_REF": "nucleus-os/nucleus/.github/workflows/deliver.yml@refs/heads/main",
		"GITHUB_EVENT_NAME":   "pull_request",
		"GITHUB_SHA":          "main",
	} {
		t.Run(key, func(t *testing.T) {
			t.Setenv(key, value)
			if verificationIdentity("workflow_dispatch") == nil {
				t.Fatal("accepted", value)
			}
		})
	}
}
