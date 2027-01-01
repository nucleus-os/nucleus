package cijobs

import (
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// platforms is a small catalog with every kind of scope: each native target,
// Android on the Linux role, a generator a Mac runs for every target, a tool
// built for Android that a Linux library also reads, and one release for
// both native targets.
func platforms() []task.Task {
	android := task.Scope{Targets: []string{catalog.AndroidTarget}}
	return scoped([]task.Task{
		{Name: "generate", Role: role.MacOS, Scope: task.Scope{Shared: true}},
		{Name: "generated-check", Role: role.MacOS, Needs: []string{"generate"}, Scope: task.Scope{Shared: true}},
		{Name: "tool", Role: role.Linux, Scope: android},
		{Name: "library.linux", Role: role.Linux, Needs: []string{"generate", "tool"}},
		{Name: "tests.linux", Role: role.Linux, Group: "tests", Needs: []string{"library.linux"}},
		{Name: "slice.linux", Needs: []string{"library.linux"}, Scope: task.Scope{Targets: []string{catalog.LinuxTarget}}},
		{Name: "library.macos", Role: role.MacOS, Needs: []string{"generate"}},
		{Name: "tests.macos", Role: role.MacOS, Group: "tests", Needs: []string{"library.macos"}},
		{Name: "slice.macos", Needs: []string{"library.macos"}, Scope: task.Scope{Targets: []string{catalog.MacOSTarget}}},
		{Name: "host.android", Role: role.Linux, Group: "android", Needs: []string{"tool"}, Scope: android},
		{Name: "project.android", Role: role.Linux, Group: "android", Needs: []string{"host.android"}, Scope: android},
		{Name: "drm.linux", Role: role.Linux, Needs: []string{"library.linux"}, Hardware: "a GPU"},
		{Name: "release", Needs: []string{"slice.macos", "slice.linux"},
			Scope: task.Scope{Targets: []string{catalog.LinuxTarget, catalog.MacOSTarget}}},
	})
}

// stored are plan results in which the named tasks are hits and every other
// task still has to be produced.
func stored(graph []task.Task, hits ...string) []plan.Result {
	var results []plan.Result
	for _, declared := range graph {
		state := plan.StatePending
		if slices.Contains(hits, declared.Name) || slices.Contains(hits, "*") {
			state = plan.StateHit
		}
		results = append(results, plan.Result{Task: declared.Name, State: state})
	}
	return results
}

// selected is the graph's selection.
func selected(t *testing.T, graph []task.Task, results []plan.Result) *Selection {
	t.Helper()
	selection, err := Select(graph, results, catalog.Hosts)
	if err != nil {
		t.Fatal(err)
	}
	return selection
}

// assigned is the job of each task a division names, and fails on a task
// assigned twice.
func assigned(t *testing.T, jobs []Job) map[string]string {
	t.Helper()
	owner := map[string]string{}
	for _, job := range jobs {
		for name := range strings.FieldsSeq(job.Tasks) {
			if earlier, twice := owner[name]; twice {
				t.Fatalf("%s is assigned to %s and %s", name, earlier, job.Name)
			}
			owner[name] = job.Name
		}
	}
	return owner
}

// A run divides exactly the hosted tasks the store lacks, and a sweep those
// it holds, whatever reads them.
func TestARunDividesTheMissesAndASweepTheHits(t *testing.T) {
	graph := platforms()
	for _, hits := range [][]string{nil, {"generate", "tool", "library.linux"}, {"library.linux"}, {"*"}} {
		selection := selected(t, graph, stored(graph, hits...))
		jobs, err := selection.Divide()
		if err != nil {
			t.Fatal(err)
		}
		sweep, err := selection.Sweep()
		if err != nil {
			t.Fatal(err)
		}
		builds, repeats := assigned(t, jobs), assigned(t, sweep)
		for _, declared := range graph {
			hit := slices.Contains(hits, declared.Name) || slices.Contains(hits, "*")
			hosted := declared.Hardware == ""
			if (builds[declared.Name] != "") != (hosted && !hit) || (repeats[declared.Name] != "") != (hosted && hit) {
				t.Errorf("with %v stored, %s builds in %q and repeats in %q", hits, declared.Name, builds[declared.Name], repeats[declared.Name])
			}
		}
	}
}

// A task that runs on any role goes with the first task it reads that has
// one, and to the Linux role when it reads none.
func TestAPortableTaskRunsWhereItsInputsAre(t *testing.T) {
	graph := scoped([]task.Task{
		{Name: "frameworks.macos", Role: role.MacOS},
		{Name: "library.linux", Role: role.Linux, Group: "tests"},
		{Name: "report", Needs: []string{"frameworks.macos", "library.linux"}, Scope: task.Scope{Shared: true}},
		{Name: "listing", Scope: task.Scope{Shared: true}},
		{Name: "digest", Needs: []string{"listing", "library.linux"}, Scope: task.Scope{Shared: true}},
	})
	jobs, err := selected(t, graph, stored(graph, "frameworks.macos")).Divide()
	if err != nil {
		t.Fatal(err)
	}
	if owner := assigned(t, jobs); owner["report"] != "macos" || owner["listing"] != "linux (sdk)" || owner["digest"] != "linux (tests)" {
		t.Fatalf("the portable tasks run in %+v", jobs)
	}
}

// A fault anywhere in the graph fails the plan.
func TestAFaultInTheGraphFailsThePlan(t *testing.T) {
	for want, graph := range map[string][]task.Task{
		"second.macos": scoped([]task.Task{
			{Name: "first.macos", Role: role.MacOS, Needs: []string{"second.macos"}},
			{Name: "second.macos", Role: role.MacOS, Needs: []string{"first.macos"}},
		}),
		"a GPU": scoped([]task.Task{
			{Name: "drm.macos", Role: role.MacOS, Hardware: "a GPU"},
			{Name: "tests.macos", Role: role.MacOS, Needs: []string{"drm.macos"}},
		}),
		"self.macos needs self.macos": scoped([]task.Task{{Name: "self.macos", Role: role.MacOS, Needs: []string{"self.macos"}}}),
		"duplicate task twice.macos":  scoped([]task.Task{{Name: "twice.macos", Role: role.MacOS}, {Name: "twice.macos", Role: role.MacOS}}),
		"declares no scope":           {{Name: "library.macos", Role: role.MacOS}},
		"plan9-386":                   {{Name: "library.macos", Role: role.MacOS, Scope: task.Scope{Targets: []string{"plan9-386"}}}},
	} {
		if _, err := Select(graph, nil, catalog.Hosts); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("the plan reports %v, want %q", err, want)
		}
	}
}

// A plan names the key of every hosted task but one that waits on an input,
// so no job derives a key it has nothing to compare with.
func TestThePlanHoldsEveryKeyAJobCompares(t *testing.T) {
	graph := scoped([]task.Task{
		{Name: "generate.macos", Role: role.MacOS},
		{Name: "library.macos", Role: role.MacOS, Needs: []string{"generate.macos"}},
		{Name: "tool.macos", Role: role.MacOS},
		{Name: "device.macos", Role: role.MacOS, Hardware: "a phone"},
	})
	results := []plan.Result{
		{Task: "generate.macos", State: plan.StatePending},
		{Task: "library.macos", State: plan.StateWaiting},
		{Task: "tool.macos", State: plan.StateHit},
	}
	for want, keys := range map[string]map[string]string{
		"":                                   {"generate.macos": "a", "tool.macos": "b"},
		"the plan holds no key for generate": {"tool.macos": "b"},
		"the plan holds no key for tool":     {"generate.macos": "a"},
		"library.macos waits on an input and has": {"generate.macos": "a", "library.macos": "c", "tool.macos": "b"},
	} {
		if err := selected(t, graph, results).Keyed(keys); (err == nil) != (want == "") || err != nil && !strings.Contains(err.Error(), want) {
			t.Errorf("with %v the plan reports %v, want %q", keys, err, want)
		}
	}
	undecided := selected(t, graph, append(results[1:], plan.Result{Task: "generate.macos", State: plan.StateBlocked}))
	if err := undecided.Keyed(map[string]string{"generate.macos": "a", "tool.macos": "b"}); err == nil || !strings.Contains(err.Error(), "decided nothing for generate") {
		t.Errorf("a blocked task planned: %v", err)
	}
}

// Each platform's package in the real catalog requires the checks of its own
// target and gates on its own machine, so another platform's cannot hold it.
func TestEachPlatformsPackageWaitsOnNoOtherPlatformsMachine(t *testing.T) {
	tasks := catalog.Tasks(framework.Release)
	selection := selected(t, tasks, nil)
	jobs, err := selection.Divide()
	if err != nil {
		t.Fatal(err)
	}
	builder := map[string]string{}
	for _, job := range jobs {
		for name := range strings.FieldsSeq(job.Tasks) {
			builder[name] = job.Role
		}
	}
	releases, err := selection.Releases(catalog.Releases)
	if err != nil {
		t.Fatal(err)
	}
	if len(releases) != len(catalog.Platforms) {
		t.Errorf("%d releases are judged, want each platform's package", len(releases))
	}
	for _, release := range releases {
		// Each package qualifies on the checks of its own platform's, and
		// waits for no other platform's.
		for target, check := range map[string]string{
			catalog.MacOSTarget: "sdk.release-check.macos-arm64", catalog.LinuxTarget: "sdk.release-check.linux-x86_64",
			catalog.WindowsTarget: "sdk.release-check.windows-x86_64", catalog.AndroidTarget: "android.distribution",
			catalog.WebTarget: "web.distribution",
		} {
			if slices.Contains(release.Checks, check) != slices.Contains(release.Targets, target) {
				t.Errorf("%s for %v requires the wrong check of %s", release.Name, release.Targets, target)
			}
		}
		own := []string{role.Linux}
		for _, target := range release.Targets {
			own = append(own, catalog.Hosts[target])
		}
		for _, name := range release.Checks {
			if !slices.Contains(own, builder[name]) {
				t.Errorf("%s waits for %s, which the %s role builds", release.Name, name, builder[name])
			}
		}
	}
}

// A run repeats what a release reads and the run builds, and what it reuses
// when the store records no reproduction of it: a run that published a
// product and stopped before repeating it leaves the repetition to the next.
func TestARunRepeatsWhatAReleaseReusesWithoutARecord(t *testing.T) {
	graph := platforms()
	closure := []string{"generate", "tool", "library.linux", "slice.linux", "library.macos", "slice.macos", "release"}

	// Everything is stored and nothing is recorded: the whole closure, on
	// the role that builds each task.
	selection := selected(t, graph, stored(graph, "*"))
	reused, err := selection.Reused([]string{"release"})
	if err != nil || !slices.Equal(reused, closure) {
		t.Fatalf("the release reuses %v, %v", reused, err)
	}
	jobs, err := selection.Reproduce([]string{"release"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	owner := assigned(t, jobs)
	for name, job := range map[string]string{
		"generate": "reproduce (macos)", "library.macos": "reproduce (macos)", "slice.macos": "reproduce (macos)", "release": "reproduce (macos)",
		"tool": "reproduce (linux)", "library.linux": "reproduce (linux)", "slice.linux": "reproduce (linux)",
	} {
		if owner[name] != job {
			t.Errorf("%s repeats in %q, want %s", name, owner[name], job)
		}
	}
	if len(owner) != len(closure) {
		t.Fatalf("an unrecorded release repeats %v", owner)
	}

	// A recorded product is not repeated; the rest still are.
	proven := map[string]bool{}
	for _, name := range closure {
		proven[name] = name != "library.linux"
	}
	if jobs, err = selection.Reproduce([]string{"release"}, proven); err != nil {
		t.Fatal(err)
	}
	if owner = assigned(t, jobs); len(owner) != 1 || owner["library.linux"] != "reproduce (linux)" {
		t.Fatalf("one unrecorded product repeats %v", owner)
	}
	proven["library.linux"] = true
	if jobs, err = selection.Reproduce([]string{"release"}, proven); err != nil || len(jobs) != 0 {
		t.Fatalf("a fully recorded release repeats %+v, %v", jobs, err)
	}

	// What the run builds has no product to record yet: it is repeated
	// whatever the store is said to hold.
	selection = selected(t, graph, stored(graph, "generate", "tool", "library.linux", "slice.linux"))
	if jobs, err = selection.Reproduce([]string{"release"}, proven); err != nil {
		t.Fatal(err)
	}
	if owner = assigned(t, jobs); len(owner) != 3 || owner["library.macos"] == "" || owner["slice.macos"] == "" || owner["release"] == "" {
		t.Fatalf("a partly built release repeats %v", owner)
	}
	if reused, err = selection.Reused([]string{"release"}); err != nil || !slices.Equal(reused, []string{"generate", "tool", "library.linux", "slice.linux"}) {
		t.Fatalf("a partly built release reuses %v, %v", reused, err)
	}
	if _, err := selection.Reused([]string{"absent"}); err == nil {
		t.Fatal("a release the catalog lacks was planned")
	}
}

// A release requires the checks of its own targets, the shared ones and what
// it reads, and nothing of another target. A sweep fetches it on the roles
// that host its targets.
func TestAReleaseRequiresWhatItsTargetsDo(t *testing.T) {
	graph := append(platforms(), scoped([]task.Task{
		// A check for Linux and Android together needs both, so it is a
		// check of a release for both, and there is none.
		{Name: "interchange.linux", Role: role.Linux, Needs: []string{"library.linux"},
			Scope: task.Scope{Targets: []string{catalog.LinuxTarget, catalog.AndroidTarget}}},
		{Name: "package.linux", Needs: []string{"slice.linux"}, Scope: task.Scope{Targets: []string{catalog.LinuxTarget}}},
		{Name: "package.macos", Needs: []string{"slice.macos"}, Scope: task.Scope{Targets: []string{catalog.MacOSTarget}}},
	})...)
	selection := selected(t, graph, stored(graph, "*"))
	releases, err := selection.Releases([]string{"package.linux", "package.macos", "release"})
	if err != nil {
		t.Fatal(err)
	}
	// The lists are closed by the targets: the Linux package requires the
	// shared generator and the Android tool its library reads, and nothing
	// that is only the Mac's or only Android's.
	want := []Release{
		{
			Name:    "package.linux",
			Targets: []string{catalog.LinuxTarget},
			Gates:   []string{"plan", "hygiene", "linux (collider tests)"},
			Checks:  []string{"generate", "generated-check", "tool", "library.linux", "tests.linux", "slice.linux", "package.linux"},
			Inputs:  []string{"generate", "tool", "library.linux", "slice.linux", "package.linux"},
		},
		{
			Name:    "package.macos",
			Targets: []string{catalog.MacOSTarget},
			Gates:   []string{"plan", "hygiene", "linux (collider tests)", "macos (collider tests)"},
			Checks:  []string{"generate", "generated-check", "library.macos", "tests.macos", "slice.macos", "package.macos"},
			Inputs:  []string{"generate", "library.macos", "slice.macos", "package.macos"},
		},
		{
			Name:    "release",
			Targets: []string{catalog.LinuxTarget, catalog.MacOSTarget},
			Gates:   []string{"plan", "hygiene", "linux (collider tests)", "macos (collider tests)"},
			Checks: []string{"generate", "generated-check", "tool", "library.linux", "tests.linux", "slice.linux", "library.macos", "tests.macos", "slice.macos",
				"release", "package.linux", "package.macos"},
			Inputs: []string{"generate", "tool", "library.linux", "slice.linux", "library.macos", "slice.macos", "release"},
		},
	}
	if len(releases) != len(want) {
		t.Fatalf("the releases are %+v", releases)
	}
	for index, got := range releases {
		want := want[index]
		if got.Name != want.Name || !slices.Equal(got.Targets, want.Targets) || !slices.Equal(got.Gates, want.Gates) ||
			!slices.Equal(got.Checks, want.Checks) || !slices.Equal(got.Inputs, want.Inputs) {
			t.Errorf("%s requires %+v, want %+v", want.Name, got, want)
		}
	}

	linux, mac := Host{Role: role.Linux, Runner: "ubuntu-26.04"}, Host{Role: role.MacOS, Runner: "xcode-27"}
	if got := selection.Fetches(releases); !slices.Equal(got, []Fetch{{linux, "package.linux release"}, {mac, "package.macos release"}}) {
		t.Errorf("a sweep fetches %+v", got)
	}
	if got := selection.Fetches(releases[:1]); !slices.Equal(got, []Fetch{{linux, "package.linux"}}) {
		t.Errorf("a sweep fetches the Linux package as %+v", got)
	}
	if _, err := selection.Releases([]string{"absent"}); err == nil {
		t.Fatal("a release the catalog lacks was decided")
	}
}
