package cijobs

import (
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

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
	judge := func(availability Availability, evidence func(string) (Evidence, bool), jobs []cirun.Conclusion) map[string]Verdict {
		t.Helper()
		// The plan an attempt ends on finds a product wherever there is
		// evidence.
		var hits []string
		for _, declared := range graph {
			if _, found := evidence(declared.Name); found {
				hits = append(hits, declared.Name)
			}
		}
		_, selection := standing(t, graph, stored(graph, hits...), availability)
		releases, err := selection.Releases(names)
		if err != nil {
			t.Fatal(err)
		}
		verdicts := map[string]Verdict{}
		for _, release := range releases {
			verdicts[release.Name] = Qualify(release, evidence, jobs)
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
	everything := Availability{Hosts: catalog.Hosts}

	all := judge(everything, evidenceExcept(), green)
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
	failed := judge(everything, evidenceExcept(macOnly...), red)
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

	// A required check that failed has no product, and blocks what requires
	// it and nothing else.
	untested := judge(everything, evidenceExcept("tests.linux"), green)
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
	once := judge(everything, unrepeated, green)
	missing(once["package.linux"], "slice.linux has no record of its reproduction")
	if once["package.macos"].Qualification == nil {
		t.Fatalf("a test without a reproduction blocks: %v", once["package.macos"].Missing)
	}

	// A gate that did not run, as in a cancelled attempt, blocks every
	// release that requires it, whatever the store holds from other runs.
	cancelled := judge(everything, evidenceExcept(), []cirun.Conclusion{green[0], {Name: "hygiene", Result: "cancelled"}, green[2]})
	missing(cancelled["package.linux"], "gate hygiene ended as cancelled")
	missing(cancelled["package.macos"], "gate hygiene ended as cancelled", "gate collider (xcode-27) did not run")

	// A release the policy holds is not judged on the store: the run does
	// not verify it. The other platform's package qualifies without the
	// suspended role's gate.
	paused := judge(suspending(Suspension{Role: role.MacOS}), evidenceExcept(), green[:3])
	if paused["package.linux"].Qualification == nil {
		t.Fatalf("the Linux package is blocked by a suspended Mac: %v", paused["package.linux"].Missing)
	}
	for _, name := range []string{"package.macos", "release"} {
		if verdict := paused[name]; verdict.Qualification != nil || len(verdict.Missing) != 1 ||
			verdict.Missing[0] != "held: the macos-arm64 role is suspended: a reason" {
			t.Errorf("%s under a suspended Mac is %+v", name, verdict)
		}
	}

	var report strings.Builder
	recorded := failed["package.linux"]
	recorded.Record = "sha256:recorded"
	ReportVerdicts(&report, strings.Repeat("b", 40), []Verdict{recorded, failed["package.macos"]})
	for _, want := range []string{
		"## Release qualification at bbbbbbbbbbbb\n",
		"- **package.linux** (linux-x86_64): qualified, recorded as sha256:recorded. 5 inputs reproduced, 2 other checks, 3 gates.\n",
		"- **package.macos** (macos-arm64): not qualified. 5 requirements lack evidence.\n",
		"  - gate collider (xcode-27) ended as failure\n",
	} {
		if !strings.Contains(report.String(), want) {
			t.Errorf("the report lacks %q:\n%s", want, report.String())
		}
	}
}

// Once a role's jobs have ended it repeats its share of what each release
// reads, for the releases whose tasks on that role all have products. A Mac
// job that failed holds back nothing on the Linux role, and the Mac still
// repeats the one input the Linux package reads from it.
func TestARoleRepeatsItsShareOfEachReleaseItsOwnJobsCompleted(t *testing.T) {
	graph, names := packaged()
	due := func(host string, proven map[string]bool, hits ...string) ([]string, []string) {
		t.Helper()
		_, selection := standing(t, graph, stored(graph, hits...), Availability{Hosts: catalog.Hosts})
		releases, err := selection.Releases(names)
		if err != nil {
			t.Fatal(err)
		}
		return selection.Due(releases, host, proven)
	}
	linuxShare := []string{"tool", "library.linux", "slice.linux", "package.linux"}
	macShare := []string{"generate", "library.macos", "slice.macos", "release", "package.macos"}

	// Everything is stored and nothing is recorded: each role repeats what
	// it runs of every release, once.
	if tasks, waiting := due(role.Linux, nil, "*"); !slices.Equal(tasks, linuxShare) || len(waiting) != 0 {
		t.Fatalf("the Linux role repeats %v and waits on %v", tasks, waiting)
	}
	if tasks, waiting := due(role.MacOS, nil, "*"); !slices.Equal(tasks, macShare) || len(waiting) != 0 {
		t.Fatalf("the Mac role repeats %v and waits on %v", tasks, waiting)
	}
	// A recorded product is not repeated.
	if tasks, _ := due(role.Linux, map[string]bool{"tool": true, "slice.linux": true}, "*"); !slices.Equal(tasks, []string{"library.linux", "package.linux"}) {
		t.Fatalf("the Linux role repeats %v beside two recorded inputs", tasks)
	}

	// The Mac's product job failed. The Linux role repeats all it runs, and
	// the Mac repeats only what the Linux package reads from it.
	withoutMac := []string{"generate", "generated-check", "tool", "library.linux", "tests.linux", "slice.linux", "host.android", "project.android", "package.linux"}
	if tasks, waiting := due(role.Linux, nil, withoutMac...); !slices.Equal(tasks, linuxShare) || len(waiting) != 0 {
		t.Fatalf("beside a failed Mac job the Linux role repeats %v and waits on %v", tasks, waiting)
	}
	tasks, waiting := due(role.MacOS, nil, withoutMac...)
	if !slices.Equal(tasks, []string{"generate"}) || !slices.Equal(waiting, []string{
		"package.macos: library.macos has no product under the key this revision derives",
		"release: library.macos has no product under the key this revision derives",
	}) {
		t.Fatalf("after its failed job the Mac role repeats %v and waits on %v", tasks, waiting)
	}

	// A failed Linux test leaves the Linux role nothing to repeat. Android,
	// which no release requires, has no product here either and changes
	// nothing. The Mac waits for no other role: it repeats its whole share,
	// of the release for both targets too.
	untested := []string{"generate", "generated-check", "tool", "library.linux", "slice.linux", "library.macos", "tests.macos", "slice.macos", "release", "package.linux", "package.macos"}
	if tasks, waiting := due(role.Linux, nil, untested...); len(tasks) != 0 || len(waiting) != 2 {
		t.Fatalf("after a failed Linux test the Linux role repeats %v and waits on %v", tasks, waiting)
	}
	if tasks, waiting := due(role.MacOS, nil, untested...); !slices.Equal(tasks, macShare) || len(waiting) != 0 {
		t.Fatalf("beside a failed Linux test the Mac role repeats %v and waits on %v", tasks, waiting)
	}
}

// A release waits for exactly the jobs that may still supply what it lacks:
// the job that runs a required task without a product, and the job that
// repeats an unrecorded input on its role.
func TestAReleaseAwaitsOnlyTheJobsThatHoldWhatItLacks(t *testing.T) {
	graph, names := packaged()
	_, selection := standing(t, graph, stored(graph, "*"), Availability{Hosts: catalog.Hosts})
	releases, err := selection.Releases(names)
	if err != nil {
		t.Fatal(err)
	}
	linux, mac := releases[0], releases[1]
	if awaited := selection.Awaited(linux, evidenceExcept()); len(awaited) != 0 {
		t.Fatalf("a release with all its evidence awaits %v", awaited)
	}
	// A test still running holds the package; the Mac's jobs do not.
	if awaited := selection.Awaited(linux, evidenceExcept("tests.linux")); !slices.Equal(awaited, []string{"linux-x86_64-tests"}) {
		t.Fatalf("the Linux package without its test awaits %v", awaited)
	}
	if awaited := selection.Awaited(mac, evidenceExcept("tests.linux")); len(awaited) != 0 {
		t.Fatalf("the Mac package awaits %v for a Linux test", awaited)
	}
	// An input without a product awaits the job that builds it and the one
	// that repeats it.
	if awaited := selection.Awaited(mac, evidenceExcept("library.macos")); !slices.Equal(awaited, []string{"macos-arm64", "reproduce-macos-arm64"}) {
		t.Fatalf("the Mac package without its library awaits %v", awaited)
	}
	// The Linux package reads one input the Mac repeats.
	unrepeated := func(name string) (Evidence, bool) {
		evidence, found := evidenceExcept()(name)
		if name == "generate" {
			evidence.Reproduction = ""
		}
		return evidence, found
	}
	if awaited := selection.Awaited(linux, unrepeated); !slices.Equal(awaited, []string{"reproduce-macos-arm64"}) {
		t.Fatalf("the Linux package awaits %v for the Mac's unrecorded input", awaited)
	}
	held := linux
	held.Held = "a reason"
	if awaited := selection.Awaited(held, evidenceExcept("tests.linux")); awaited != nil {
		t.Fatalf("a held release awaits %v", awaited)
	}
}
