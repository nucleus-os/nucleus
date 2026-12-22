package cijobs

import (
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// An attempt that publishes nothing is judged by the results its jobs kept
// beside what the store held already. A release that met the rest has
// passed, one whose job had no machine is untested, and one whose job built
// nothing has failed.
func TestAnAttemptThatPublishesNothingIsJudgedByItsResults(t *testing.T) {
	graph, names := packaged()
	held := []string{"generate", "generated-check", "tool"}
	selection := selected(t, graph, stored(graph, held...))
	releases, err := selection.Releases(names)
	if err != nil {
		t.Fatal(err)
	}
	work, err := selection.Work(names, nil)
	if err != nil {
		t.Fatal(err)
	}
	work.Unpublished = true
	executed := func(name string) plan.Result {
		return plan.Result{Task: name, Key: "key of " + name, State: plan.StateExecuted, Outputs: map[string]string{"release": "digest of " + name}}
	}
	linuxWork := []plan.Result{executed("library.linux"), executed("tests.linux"), executed("slice.linux"), executed("package.linux")}
	judge := func(results []plan.Result, macOS string) map[string]Verdict {
		built := Built(results)
		evidence := func(name string) (Evidence, bool) {
			if slices.Contains(held, name) {
				return Evidence{Task: name, Key: "key of " + name, Product: "product of " + name}, true
			}
			found, ok := built[name]
			return found, ok
		}
		jobs := []cirun.Conclusion{
			{Name: "plan", Result: "success"}, {Name: "hygiene", Result: "success"},
			{Name: "collider (ubuntu-26.04)", Result: "success"}, {Name: "collider (xcode-27)", Result: "success"},
			{Name: "linux-x86_64", Result: "success"}, {Name: "linux-x86_64-tests", Result: "success"}, {Name: "macos-arm64", Result: macOS},
		}
		verdicts := map[string]Verdict{}
		for _, release := range releases {
			verdicts[release.Name] = Qualify(release, evidence, jobs, work)
		}
		return verdicts
	}

	waited := judge(linuxWork, cirun.Unstarted)
	linux := waited["package.linux"]
	if linux.Standing != StandingPassed || linux.Qualification.Package() != "digest of package.linux" || linux.Qualification.PackageKey() != "key of package.linux" {
		t.Errorf("the Linux package is %+v", linux)
	}
	if got := waited["package.macos"]; got.Standing != StandingUntested || got.Qualification != nil {
		t.Errorf("the macOS package without a machine is %+v", got)
	}
	if got := judge(linuxWork, "failure")["package.macos"]; got.Standing != StandingFailed {
		t.Errorf("the macOS package whose job failed is %+v", got)
	}

	// Only a result this attempt's jobs executed under the declared
	// toolchains is evidence.
	for name, spoil := range map[string]func(*plan.Result){
		"failed": func(result *plan.Result) { result.State = plan.StateFailed },
		"local":  func(result *plan.Result) { result.Local = true },
	} {
		spoiled := slices.Clone(linuxWork)
		spoil(&spoiled[1])
		if got := judge(spoiled, cirun.Unstarted)["package.linux"]; got.Standing != StandingFailed {
			t.Errorf("with a %s test the Linux package is %+v", name, got)
		}
	}

	var report strings.Builder
	ReportVerdicts(&report, "c", []Verdict{linux})
	if !strings.Contains(report.String(), "- **package.linux** (linux-x86_64): passed. 7 checks, 3 gates.\n") {
		t.Errorf("the report reads:\n%s", report.String())
	}
}

// packaged is the platforms catalog with a package for each native target
// beside the release for both.
func packaged() ([]task.Task, []string) {
	graph := append(platforms(), scoped([]task.Task{
		{Name: "package.linux", Needs: []string{"slice.linux"}, Scope: task.Scope{Targets: []string{catalog.LinuxTarget}}},
		{Name: "package.macos", Needs: []string{"slice.macos"}, Scope: task.Scope{Targets: []string{catalog.MacOSTarget}}},
	})...)
	return graph, []string{"package.linux", "package.macos", "release"}
}

// evidenceExcept is evidence for every task except the named ones: a product
// under the key, with its outputs and the record of its reproduction.
func evidenceExcept(without ...string) func(string) (Evidence, bool) {
	return func(name string) (Evidence, bool) {
		if slices.Contains(without, name) {
			return Evidence{}, false
		}
		return Evidence{
			Task: name, Key: "key of " + name, Product: "product of " + name,
			Outputs: map[string]string{"out": "output of " + name}, Reproduction: "reproduction of " + name,
		}, true
	}
}

// Each release is judged alone against its own closed list. The Linux package
// qualifies in an attempt whose Mac jobs failed and left the Mac's tasks
// without products, and carries exactly its own evidence: every input with
// its outputs and reproduction, every other check by key and product, and the
// gates that checked the revision.
func TestAReleaseQualifiesOnItsOwnEvidenceWhileAnotherTargetFails(t *testing.T) {
	graph, names := packaged()
	judge := func(evidence func(string) (Evidence, bool), jobs []cirun.Conclusion) map[string]Verdict {
		t.Helper()
		// The plan an attempt ends on finds a product wherever there is
		// evidence.
		var hits []string
		for _, declared := range graph {
			if _, found := evidence(declared.Name); found {
				hits = append(hits, declared.Name)
			}
		}
		selection := selected(t, graph, stored(graph, hits...))
		releases, err := selection.Releases(names)
		if err != nil {
			t.Fatal(err)
		}
		proven := map[string]bool{}
		for _, name := range hits {
			found, _ := evidence(name)
			proven[name] = found.Reproduction != ""
		}
		work, err := selection.Work(names, proven)
		if err != nil {
			t.Fatal(err)
		}
		verdicts := map[string]Verdict{}
		for _, release := range releases {
			verdicts[release.Name] = Qualify(release, evidence, jobs, work)
		}
		return verdicts
	}
	missing := func(verdict Verdict, want ...string) {
		t.Helper()
		if verdict.Qualification != nil {
			t.Errorf("%s qualified without %v", verdict.Release, want)
		}
		for _, requirement := range want {
			if !slices.Contains(verdict.Missing, requirement) {
				t.Errorf("%s misses %q, want %q", verdict.Release, verdict.Missing, requirement)
			}
		}
	}
	green := []cirun.Conclusion{
		{Name: "plan", Result: "success"}, {Name: "hygiene", Result: "success"},
		{Name: "collider (ubuntu-26.04)", Result: "success"}, {Name: "collider (xcode-27)", Result: "success"},
		{Name: "linux-x86_64-tests", Result: "success"}, {Name: "macos-arm64", Result: "success"},
	}

	all := judge(evidenceExcept(), green)
	for _, name := range names {
		if all[name].Qualification == nil || len(all[name].Missing) != 0 {
			t.Fatalf("%s with all its evidence is %+v", name, all[name])
		}
	}
	linux := all["package.linux"].Qualification
	var inputs, checks []string
	for _, evidence := range linux.Inputs {
		inputs = append(inputs, evidence.Task)
		if evidence.Key != "key of "+evidence.Task || evidence.Product != "product of "+evidence.Task ||
			evidence.Outputs["out"] != "output of "+evidence.Task || evidence.Reproduction != "reproduction of "+evidence.Task {
			t.Errorf("the input %s is recorded as %+v", evidence.Task, evidence)
		}
	}
	for _, evidence := range linux.Checks {
		checks = append(checks, evidence.Task)
		if evidence.Key == "" || evidence.Product == "" || evidence.Outputs != nil || evidence.Reproduction != "" {
			t.Errorf("the check %s is recorded as %+v", evidence.Task, evidence)
		}
	}
	if !slices.Equal(inputs, []string{"generate", "tool", "library.linux", "slice.linux", "package.linux"}) ||
		!slices.Equal(checks, []string{"generated-check", "tests.linux"}) {
		t.Fatalf("the Linux package records the inputs %v and the checks %v", inputs, checks)
	}
	if want := green[:3]; !slices.Equal(linux.Attempt.Jobs, want) || !slices.Equal(linux.Targets, []string{catalog.LinuxTarget}) {
		t.Fatalf("the Linux package records the gates %+v for %v", linux.Attempt.Jobs, linux.Targets)
	}

	// The Mac's Collider check and its product job failed: its tasks have no
	// products under this revision's keys. The Linux package still qualifies,
	// and the verdicts of the other two name every requirement they lack.
	red := slices.Clone(green)
	red[3].Result, red[5].Result = "failure", "failure"
	macOnly := []string{"library.macos", "tests.macos", "slice.macos", "package.macos", "release"}
	failed := judge(evidenceExcept(macOnly...), red)
	if failed["package.linux"].Qualification == nil {
		t.Fatalf("the Linux package is blocked by the Mac: %v", failed["package.linux"].Missing)
	}
	missing(failed["package.macos"], "gate collider (xcode-27) ended as failure",
		"library.macos has no product under the key this revision derives",
		"tests.macos has no product under the key this revision derives",
		"package.macos has no product under the key this revision derives")
	missing(failed["release"], "gate collider (xcode-27) ended as failure",
		"release has no product under the key this revision derives")
	if len(failed["package.macos"].Missing) != 5 {
		t.Errorf("the Mac package misses %q", failed["package.macos"].Missing)
	}
	stands := func(verdicts map[string]Verdict, linux, macOS, release string) {
		t.Helper()
		for name, want := range map[string]string{"package.linux": linux, "package.macos": macOS, "release": release} {
			if got := verdicts[name].Standing; got != want {
				t.Errorf("%s is %s, want %s: %q", name, got, want, verdicts[name].Missing)
			}
		}
	}
	stands(failed, StandingQualified, StandingFailed, StandingFailed)

	// With no machine for the Mac's jobs nothing was shown against it. What
	// read its products could not be tried, whichever job was to build it.
	unavailable := func(jobs ...string) []cirun.Conclusion {
		ended := slices.Clone(green)
		for index := range ended {
			if slices.Contains(jobs, ended[index].Name) {
				ended[index].Result = cirun.Unstarted
			}
		}
		return ended
	}
	absent := judge(evidenceExcept(macOnly...), unavailable("macos-arm64", "collider (xcode-27)"))
	stands(absent, StandingQualified, StandingUntested, StandingUntested)
	missing(absent["package.macos"], "gate collider (xcode-27) had no machine")
	// A failure stands however much else had no machine.
	collided := unavailable("macos-arm64")
	collided[3].Result = "failure"
	stands(judge(evidenceExcept(macOnly...), collided), StandingQualified, StandingFailed, StandingFailed)
	stands(judge(evidenceExcept(append([]string{"tests.linux"}, macOnly...)...), unavailable("macos-arm64")),
		StandingFailed, StandingUntested, StandingFailed)
	// The products can be there and only their repetition lack a machine.
	halved := func(name string) (Evidence, bool) {
		evidence, found := evidenceExcept()(name)
		if name == "slice.macos" {
			evidence.Reproduction = ""
		}
		return evidence, found
	}
	stands(judge(halved, append(slices.Clone(green), cirun.Conclusion{Name: "reproduce-macos-arm64", Result: cirun.Unstarted})),
		StandingQualified, StandingUntested, StandingUntested)
	stands(judge(halved, append(slices.Clone(green), cirun.Conclusion{Name: "reproduce-macos-arm64", Result: "failure"})),
		StandingQualified, StandingFailed, StandingFailed)

	// A required check that failed has no product, and blocks what requires
	// it and nothing else.
	untested := judge(evidenceExcept("tests.linux"), green)
	missing(untested["package.linux"], "tests.linux has no product under the key this revision derives")
	missing(untested["release"], "tests.linux has no product under the key this revision derives")
	if untested["package.macos"].Qualification == nil {
		t.Fatalf("a failed Linux test blocks the Mac package: %v", untested["package.macos"].Missing)
	}

	// An input without the record of its reproduction blocks; a check that
	// is no input needs none.
	unrepeated := func(name string) (Evidence, bool) {
		evidence, found := evidenceExcept()(name)
		if name == "slice.linux" || name == "tests.macos" {
			evidence.Reproduction = ""
		}
		return evidence, found
	}
	once := judge(unrepeated, green)
	missing(once["package.linux"], "slice.linux has no record of its reproduction")
	if once["package.macos"].Qualification == nil {
		t.Fatalf("a test without a reproduction blocks: %v", once["package.macos"].Missing)
	}

	// A gate that did not run, as in a cancelled attempt, blocks every
	// release that requires it, whatever the store holds from other runs.
	cancelled := judge(evidenceExcept(), []cirun.Conclusion{green[0], {Name: "hygiene", Result: "cancelled"}, green[2]})
	missing(cancelled["package.linux"], "gate hygiene ended as cancelled")
	missing(cancelled["package.macos"], "gate hygiene ended as cancelled", "gate collider (xcode-27) did not run")

	var report strings.Builder
	recorded := failed["package.linux"]
	recorded.Record = "sha256:recorded"
	ReportVerdicts(&report, strings.Repeat("b", 40), []Verdict{recorded, failed["package.macos"], absent["release"]})
	for _, want := range []string{
		"## Platforms at bbbbbbbbbbbb\n",
		"- **package.linux** (linux-x86_64): qualified, recorded as sha256:recorded. 5 inputs reproduced, 2 other checks, 3 gates.\n",
		"- **package.macos** (macos-arm64): failed. 5 requirements lack evidence.\n",
		"  - gate collider (xcode-27) ended as failure\n",
		"): untested, for want of a machine. ",
	} {
		if !strings.Contains(report.String(), want) {
			t.Errorf("the report lacks %q:\n%s", want, report.String())
		}
	}
}
