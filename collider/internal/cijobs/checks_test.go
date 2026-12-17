package cijobs

import (
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cirun"
)

func TestCheckScope(t *testing.T) {
	for _, tc := range []struct {
		path string
		want string
	}{
		{"", ""},
		{"frameworks/Leaf.swift", "Linux Catalog race tests,Linux Launcher and setup,macOS Catalog race tests,macOS Launcher and setup,swift,licenses,docs"},
		{"tools/git-hooks/check", "Linux Catalog race tests,Linux Launcher and setup,macOS Catalog race tests,macOS Launcher and setup,shell,licenses,docs"},
		{".agents/skills/collider/SKILL.md", "Linux Go race suite,Linux Catalog race tests,Linux Launcher and setup,macOS Go race suite,macOS Catalog race tests,macOS Launcher and setup,skills,licenses,docs"},
		{".swift-format", "swift,licenses,docs"},
		{"collider/internal/plan/plan_test.go", "Linux Go race suite,Linux Catalog race tests,Linux Launcher and setup,macOS Go race suite,macOS Catalog race tests,macOS Launcher and setup,go,skills,licenses,docs"},
		{"collider/roles.json", "all"},
		{"collider/hosted-availability.json", "all"},
		{"collider/toolchain/toolchain-inputs.json", "all"},
		{"collider/toolchain/pkgconfig/nucleus-compositor-drm.pc", "all"},
		{"collider/cmd/collider/jobs.go", "all"},
		{"tools/install-go.sh", "all"},
		{"tools/install-swift-toolchain-linux.sh", "all"},
		{"tools/install-linux-role-packages.sh", "all"},
		{"collider/internal/plan/fixture.sh", "Linux Go race suite,Linux Catalog race tests,Linux Launcher and setup,macOS Go race suite,macOS Catalog race tests,macOS Launcher and setup,go,skills,shell,licenses,docs"},
		{".github/workflows/ci.yml", "all"},
		{"tools/collider", "all"},
		{"unknown", "all"},
	} {
		coverage := cirun.Coverage{Revision: "baseline"}
		if tc.path != "" {
			coverage.Changed = []string{tc.path}
		}
		checks := CheckScope(coverage)
		var run []string
		for _, c := range checks {
			if c.Reason != "" {
				run = append(run, c.Name)
			}
		}
		got := strings.Join(run, ",")
		if len(run) == len(checks) {
			got = "all"
		}
		if got != tc.want {
			t.Errorf("%q: %s, want %s", tc.path, got, tc.want)
		}
	}
	for _, c := range CheckScope(cirun.Coverage{}) {
		if c.Reason == "" {
			t.Error("reuse without evidence", c.Name)
		}
	}
	// Changing policy in a mixed revision always forces all checks.
	checks := CheckScope(cirun.Coverage{Revision: "old", Changed: []string{"frameworks/Value.swift", "collider/internal/cirun/coverage.go"}})
	if slices.ContainsFunc(checks, func(c Check) bool { return c.Reason == "" }) {
		t.Fatal("policy was reused")
	}
}
