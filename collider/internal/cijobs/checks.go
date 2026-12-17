package cijobs

import (
	"fmt"
	"io"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/cirun"
)

type Check struct {
	Name   string
	Reason string
}

// CheckScope predicts which checks must rerun. No caller may use an
// empty product matrix or the result of a contributor run as coverage.
// The real catalog tests read tracked sources independently of Go's
// package graph. Treat them separately from isolated tests.
func CheckScope(coverage cirun.Coverage) []Check {
	const (
		race     = "Go race suite"
		catalog  = "Catalog race tests"
		launcher = "Launcher and setup"
	)
	var checks []Check
	for _, role := range []string{"Linux", "macOS"} {
		for _, check := range []string{race, catalog, launcher} {
			checks = append(checks, Check{Name: role + " " + check})
		}
	}
	for _, section := range []string{"swift", "go", "skills", "shell", "licenses", "docs"} {
		checks = append(checks, Check{Name: section})
	}
	require := func(name, reason string) {
		for i, c := range checks {
			if (name == "" || name == c.Name || strings.HasSuffix(c.Name, " "+name)) && c.Reason == "" {
				checks[i].Reason = reason
			}
		}
	}
	if coverage.Revision == "" {
		require("", "no verified baseline")
		return checks
	}
	requireCatalog := func(reason string) {
		require(catalog, reason)
		require(launcher, "check the allocated runner")
	}
	for _, path := range coverage.Changed {
		require("docs", "links or inventory may change")
		require("licenses", "a tracked file or pinned component may change")
		// The hygiene pathspecs span the entire checkout, including
		// files under Collider and the generated skill.
		shell := strings.HasSuffix(path, ".sh") || strings.HasPrefix(path, "tools/git-hooks/")
		swift := strings.HasSuffix(path, ".swift")
		if shell {
			require("shell", "shell inputs changed")
		}
		if swift {
			require("swift", "Swift source membership or content changed")
		}
		if strings.HasSuffix(path, ".go") {
			require("go", "Go source membership or content changed")
		}
		switch {
		case strings.HasPrefix(path, ".github/"), path == "collider/cmd/collider/jobs.go",
			strings.HasPrefix(path, "collider/internal/cijobs/"), strings.HasPrefix(path, "collider/internal/cirun/"),
			path == "collider/roles.json", path == PolicyPath, strings.HasPrefix(path, "collider/toolchain/"), path == "tools/collider", strings.HasPrefix(path, "tools/install-"),
			path == "tools/check-hygiene.sh", path == "tools/check-docs.py":
			require("", "workflow, role or check policy changed")
		case strings.HasPrefix(path, "collider/"):
			for _, name := range []string{race, catalog, launcher, "go", "skills"} {
				require(name, "Collider inputs changed")
			}
		case strings.HasPrefix(path, ".agents/skills/collider/"):
			require("skills", "generated skill changed")
			require(race, "skill test reads the generated files")
			requireCatalog("included in the full race suite")
		case path == ".swift-format":
			require("swift", "formatter configuration changed")
		case swift, shell:
			requireCatalog("catalog reads the checkout")
		case strings.HasSuffix(path, ".md"), strings.HasPrefix(path, "docs/") && strings.HasSuffix(path, ".txt"):
			requireCatalog("catalog may package documentation")
		default:
			require("", "unknown input scope")
		}
	}
	return checks
}

// ReportCheckScope is observational until qualification compares it to
// full runs. Do not use this summary to authorize skipping a job.
func ReportCheckScope(w io.Writer, coverage cirun.Coverage) {
	fmt.Fprintln(w, "## Check selection trial\n\nAll checks still run.")
	if coverage.Revision != "" {
		fmt.Fprintf(w, "\nProtected baseline %s, %d changed paths.\n", coverage.Revision, len(coverage.Changed))
	}
	fmt.Fprintln(w, "\n| Check | Projection | Reason |\n| --- | --- | --- |")
	for _, c := range CheckScope(coverage) {
		action, reason := "run", c.Reason
		if reason == "" {
			action, reason = "reuse", "same inputs and policy"
		}
		fmt.Fprintf(w, "| %s | %s | %s |\n", c.Name, action, reason)
	}
}
