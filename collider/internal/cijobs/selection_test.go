package cijobs

import (
	"maps"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// suspending is an availability with complete entries for the suspensions.
func suspending(entries ...Suspension) Availability {
	for index := range entries {
		entries[index].Owner, entries[index].Reason, entries[index].Resume = "an owner", "a reason", "a condition"
	}
	return Availability{Hosts: catalog.Hosts, Policy: Policy{Suspensions: entries}}
}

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

// standing is each hosted task's state under the availability.
func standing(t *testing.T, graph []task.Task, results []plan.Result, availability Availability) (map[string]Root, *Selection) {
	t.Helper()
	selection, err := Select(graph, results, availability)
	if err != nil {
		t.Fatal(err)
	}
	coverage := selection.Coverage()
	roots := map[string]Root{}
	for _, root := range slices.Concat(coverage.Suspended, coverage.Blocked) {
		roots[root.Task] = root
	}
	selected := 0
	for _, declared := range graph {
		if _, outstanding := roots[declared.Name]; declared.Hardware == "" && !outstanding {
			roots[declared.Name] = Root{Task: declared.Name, State: Selected}
			selected++
		}
	}
	if coverage.Selected != selected {
		t.Fatalf("coverage counts %d selected tasks of %d", coverage.Selected, selected)
	}
	return roots, selection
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

func standings(t *testing.T, roots map[string]Root, want map[string]string) {
	t.Helper()
	for name, state := range want {
		if roots[name].State != state {
			t.Errorf("%s is %s, want %s: %+v", name, roots[name].State, state, roots[name])
		}
	}
}

// With nothing suspended a run selects every hosted task, whatever the store
// holds, and divides exactly the misses.
func TestNothingSuspendedSelectsEveryHostedTask(t *testing.T) {
	graph := platforms()
	for _, hits := range [][]string{nil, {"generate", "tool", "library.linux"}, {"*"}} {
		roots, selection := standing(t, graph, stored(graph, hits...), Availability{Hosts: catalog.Hosts})
		for _, declared := range graph {
			if declared.Hardware == "" && roots[declared.Name].State != Selected {
				t.Errorf("with %v stored, %s is %+v", hits, declared.Name, roots[declared.Name])
			}
		}
		if _, hardware := roots["drm.linux"]; hardware {
			t.Error("a task that needs hardware is a hosted root")
		}
		jobs, err := selection.Divide()
		if err != nil {
			t.Fatal(err)
		}
		owner := assigned(t, jobs)
		for _, declared := range graph {
			_, runs := owner[declared.Name]
			missing := declared.Hardware == "" && !slices.Contains(hits, declared.Name) && !slices.Contains(hits, "*")
			if runs != missing {
				t.Errorf("with %v stored, %s runs: %t", hits, declared.Name, runs)
			}
		}
	}
}

// A suspended role runs nothing and takes the target it hosts. What it would
// have produced blocks the tasks that read it, each with the path to the
// missing producer, until the store holds it: then they run without it.
func TestASuspendedRoleBlocksOnlyWhatReadsItsMissingProducts(t *testing.T) {
	graph := platforms()
	paused := suspending(Suspension{Role: role.MacOS})

	// A cold store: the Mac's generator output exists nowhere.
	roots, selection := standing(t, graph, stored(graph), paused)
	standings(t, roots, map[string]string{
		"generate": Suspended, "generated-check": Suspended, "library.macos": Suspended, "tests.macos": Suspended,
		"slice.macos": Suspended, "release": Suspended,
		"library.linux": Blocked, "tests.linux": Blocked, "slice.linux": Blocked,
		"tool": Selected, "host.android": Selected, "project.android": Selected,
	})

	blocked := roots["tests.linux"]
	if !slices.Equal(blocked.Path, []string{"tests.linux", "library.linux", "generate"}) ||
		!strings.Contains(blocked.Reason, "generate") || !strings.Contains(blocked.Reason, role.MacOS) || !strings.Contains(blocked.Reason, "a reason") {
		t.Fatalf("the blocked test names no path or reason: %+v", blocked)
	}
	if !strings.Contains(roots["release"].Reason, "the "+role.MacOS+" role is suspended: a reason") {
		t.Fatalf("the release for both targets: %+v", roots["release"])
	}
	jobs, err := selection.Divide()
	if err != nil {
		t.Fatal(err)
	}
	if owner := assigned(t, jobs); len(owner) != 3 || owner["tool"] != "linux-x86_64" || owner["project.android"] != "linux-x86_64-android" {
		t.Fatalf("a cold store under the suspension ran %+v", jobs)
	}

	// A partial store: the generator's product is there, attested, and the
	// Linux tasks reuse it. The Mac's own verification stays outstanding.
	roots, selection = standing(t, graph, stored(graph, "generate", "tool"), paused)
	standings(t, roots, map[string]string{
		"generate": Suspended, "library.macos": Suspended, "release": Suspended,
		"library.linux": Selected, "tests.linux": Selected, "slice.linux": Selected,
	})

	if jobs, err = selection.Divide(); err != nil {
		t.Fatal(err)
	}
	owner := assigned(t, jobs)
	for name, job := range map[string]string{
		"library.linux": "linux-x86_64", "tests.linux": "linux-x86_64-tests", "slice.linux": "linux-x86_64",
		"host.android": "linux-x86_64-android", "project.android": "linux-x86_64-android",
	} {
		if owner[name] != job {
			t.Errorf("%s runs in %q, want %s", name, owner[name], job)
		}
	}
	if len(owner) != 5 || slices.ContainsFunc(jobs, func(job Job) bool { return job.Role == role.MacOS }) {
		t.Fatalf("a partial store under the suspension ran %+v", jobs)
	}

	// A full store: nothing runs, and the suspended verification is still
	// reported, because a stored product is not this run's check.
	roots, selection = standing(t, graph, stored(graph, "*"), paused)
	standings(t, roots, map[string]string{"tests.macos": Suspended, "release": Suspended, "tests.linux": Selected})
	if jobs, err = selection.Divide(); err != nil || len(jobs) != 0 {
		t.Fatalf("a full store ran %+v, %v", jobs, err)
	}
	sweep, err := selection.Sweep()
	if err != nil {
		t.Fatal(err)
	}
	swept := assigned(t, sweep)
	if _, repeated := swept["tests.macos"]; repeated || swept["tests.linux"] == "" || swept["release"] != "" ||
		slices.ContainsFunc(sweep, func(job Job) bool { return job.Role == role.MacOS }) {
		t.Fatalf("the sweep under the suspension: %+v", sweep)
	}
}

// A suspended target stops its own tasks and nothing else: the role that
// hosts it keeps running, a tool built for it is still produced for a task
// of another scope, and a release for several targets waits for all of them.
func TestASuspendedTargetLeavesItsRoleRunning(t *testing.T) {
	graph := platforms()

	roots, selection := standing(t, graph, stored(graph), suspending(Suspension{Target: catalog.AndroidTarget}))
	standings(t, roots, map[string]string{
		"tool": Suspended, "host.android": Suspended, "project.android": Suspended,
		"library.linux": Selected, "tests.linux": Selected, "tests.macos": Selected, "release": Selected,
	})

	jobs, err := selection.Divide()
	if err != nil {
		t.Fatal(err)
	}
	owner := assigned(t, jobs)
	if owner["tool"] != "linux-x86_64" || owner["host.android"] != "" || owner["project.android"] != "" || owner["release"] == "" {
		t.Fatalf("the Android suspension ran %+v", jobs)
	}

	roots, selection = standing(t, graph, stored(graph), suspending(Suspension{Target: catalog.LinuxTarget}))
	standings(t, roots, map[string]string{
		"library.linux": Suspended, "tests.linux": Suspended, "slice.linux": Suspended, "release": Suspended,
		"generate": Selected, "generated-check": Selected, "tests.macos": Selected, "slice.macos": Selected,
		"tool": Selected, "host.android": Selected, "project.android": Selected,
	})

	if jobs, err = selection.Divide(); err != nil {
		t.Fatal(err)
	}
	owner = assigned(t, jobs)
	if owner["project.android"] != "linux-x86_64-android" || owner["tool"] != "linux-x86_64" || owner["library.linux"] != "" || owner["slice.macos"] == "" {
		t.Fatalf("the Linux target's suspension ran %+v", jobs)
	}
	reproduce, err := selection.Reproduce([]string{"release"}, nil)
	if err != nil || len(reproduce) != 0 {
		t.Fatalf("a release the run does not select is reproduced: %+v, %v", reproduce, err)
	}
}

// A task that runs on any role goes to one that is available, with a stored
// product of the suspended role as its input.
func TestAPortableTaskRunsOnAnAvailableRole(t *testing.T) {
	graph := scoped([]task.Task{
		{Name: "frameworks.macos", Role: role.MacOS},
		{Name: "library.linux", Role: role.Linux, Group: "tests"},
		{Name: "report", Needs: []string{"frameworks.macos", "library.linux"}, Scope: task.Scope{Shared: true}},
		{Name: "listing", Scope: task.Scope{Shared: true}},
	})
	results := stored(graph, "frameworks.macos")
	_, selection := standing(t, graph, results, Availability{Hosts: catalog.Hosts})
	jobs, err := selection.Divide()
	if err != nil {
		t.Fatal(err)
	}
	if owner := assigned(t, jobs); owner["report"] != "macos-arm64" || owner["listing"] != "linux-x86_64" {
		t.Fatalf("with every role available: %+v", jobs)
	}
	roots, selection := standing(t, graph, results, suspending(Suspension{Role: role.MacOS}))
	standings(t, roots, map[string]string{"report": Selected, "frameworks.macos": Suspended})
	if jobs, err = selection.Divide(); err != nil {
		t.Fatal(err)
	}
	if owner := assigned(t, jobs); owner["report"] != "linux-x86_64-tests" || owner["listing"] != "linux-x86_64" {
		t.Fatalf("with the Mac suspended: %+v", jobs)
	}
	roots, selection = standing(t, graph, results, suspending(Suspension{Role: role.Linux}))
	standings(t, roots, map[string]string{"report": Blocked, "listing": Selected, "library.linux": Suspended})
	if jobs, err = selection.Divide(); err != nil {
		t.Fatal(err)
	}
	if owner := assigned(t, jobs); len(owner) != 1 || owner["listing"] != "macos-arm64" {
		t.Fatalf("with Linux suspended: %+v", jobs)
	}
	roots, selection = standing(t, graph, results, suspending(Suspension{Role: role.Linux}, Suspension{Role: role.MacOS}))
	standings(t, roots, map[string]string{"report": Blocked, "listing": Blocked})
	if jobs, err = selection.Divide(); err != nil || len(jobs) != 0 {
		t.Fatalf("with every role suspended: %+v, %v", jobs, err)
	}
}

// The whole graph is checked before any suspension applies: a fault among a
// suspended target's tasks still fails the plan.
func TestAFaultBehindASuspensionStillFailsThePlan(t *testing.T) {
	paused := suspending(Suspension{Role: role.MacOS})
	cycle := scoped([]task.Task{
		{Name: "library.linux", Role: role.Linux},
		{Name: "first.macos", Role: role.MacOS, Needs: []string{"second.macos"}},
		{Name: "second.macos", Role: role.MacOS, Needs: []string{"first.macos"}},
	})
	if _, err := Select(cycle, nil, paused); err == nil || !strings.Contains(err.Error(), "second.macos") {
		t.Fatalf("a cycle behind the suspension: %v", err)
	}
	hardware := scoped([]task.Task{
		{Name: "drm.macos", Role: role.MacOS, Hardware: "a GPU"},
		{Name: "tests.macos", Role: role.MacOS, Needs: []string{"drm.macos"}},
	})
	if _, err := Select(hardware, nil, paused); err == nil || !strings.Contains(err.Error(), "a GPU") {
		t.Fatalf("a hosted task that needs hardware behind the suspension: %v", err)
	}
	unscoped := []task.Task{{Name: "library.macos", Role: role.MacOS}}
	if _, err := Select(unscoped, nil, paused); err == nil || !strings.Contains(err.Error(), "declares no scope") {
		t.Fatalf("a task with no scope behind the suspension: %v", err)
	}
	unhosted := []task.Task{{Name: "library.macos", Role: role.MacOS, Scope: task.Scope{Targets: []string{"plan9-386"}}}}
	if _, err := Select(unhosted, nil, paused); err == nil || !strings.Contains(err.Error(), "plan9-386") {
		t.Fatalf("a task for a target no role hosts: %v", err)
	}
}

// A policy says exactly what is suspended, by whom, why and until when, or
// it is refused: the run does not guess at an entry.
func TestThePolicyRefusesWhatItCannotActOnExactly(t *testing.T) {
	entry := func(fields string) string {
		return `{"suspensions": [{` + fields + `, "owner": "an owner", "reason": "a reason", "resume": "a condition"}]}`
	}
	for _, valid := range []string{
		`{"suspensions": []}`,
		entry(`"role": "macos-arm64"`),
		entry(`"target": "android-arm64"`),
		`{"suspensions": [
			{"role": "macos-arm64", "owner": "a", "reason": "b", "resume": "c"},
			{"target": "android-arm64", "owner": "a", "reason": "b", "resume": "c"}]}`,
	} {
		if _, err := ParsePolicy([]byte(valid), catalog.Hosts); err != nil {
			t.Errorf("%s: %v", valid, err)
		}
	}
	for policy, want := range map[string]string{
		``:                               "EOF",
		`{}`:                             "lists no suspensions",
		`{"suspensions": null}`:          "lists no suspensions",
		`{"suspensions": [], "note": 1}`: "unknown field",
		`{"suspensions": []} {}`:         "data follows",
		entry(`"target": "macos-arm64", "until": "Friday"`):                                        "unknown field",
		entry(`"target": "plan9-386"`):                                                             `the target "plan9-386"`,
		entry(`"role": "android-arm64"`):                                                           `the role "android-arm64"`,
		entry(`"role": "macos-arm64", "target": "macos-arm64"`):                                    "one of them",
		`{"suspensions": [{"owner": "a", "reason": "b", "resume": "c"}]}`:                          "one of them",
		`{"suspensions": [{"target": "macos-arm64", "reason": "b", "resume": "c"}]}`:               "lacks an owner",
		`{"suspensions": [{"target": "macos-arm64", "owner": "a", "reason": " ", "resume": "c"}]}`: "lacks a reason",
		`{"suspensions": [{"role": "macos-arm64", "owner": "a", "reason": "b"}]}`:                  "lacks a condition for resuming",
		`{"suspensions": [
			{"target": "android-arm64", "owner": "a", "reason": "b", "resume": "c"},
			{"target": "android-arm64", "owner": "d", "reason": "e", "resume": "f"}]}`: "repeats the suspension of android-arm64",
		`{"suspensions": [
			{"target": "android-arm64", "owner": "a", "reason": "b", "resume": "c"},
			{"role": "linux-x86_64", "owner": "d", "reason": "e", "resume": "f"}]}`: "already covers",
	} {
		if _, err := ParsePolicy([]byte(policy), catalog.Hosts); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%s: %v, want an error naming %q", policy, err, want)
		}
	}
}

// The checkout's policy reads as one, and the catalog under it divides.
func TestTheCheckoutsPolicyGovernsTheCatalog(t *testing.T) {
	policy, err := LoadPolicy("../../..", catalog.Hosts)
	if err != nil {
		t.Fatal(err)
	}
	selection, err := Select(catalog.Tasks(framework.Release), nil, Availability{Hosts: catalog.Hosts, Policy: policy})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := selection.Divide(); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadPolicy(t.TempDir(), catalog.Hosts); err == nil {
		t.Fatal("a checkout without the policy file planned")
	}
}

// Each suspension takes out of the real catalog what it names and nothing
// else: the other targets keep every check, and nothing they need is missed.
func TestEachSuspensionOfTheCatalogKeepsTheOtherTargetsChecks(t *testing.T) {
	tasks := catalog.Tasks(framework.Release)
	hosted := 0
	for _, declared := range tasks {
		if declared.Hardware == "" {
			hosted++
		}
	}
	full, err := divided(tasks, nil)
	if err != nil {
		t.Fatal(err)
	}
	everything := assigned(t, full)
	if len(everything) != hosted {
		t.Fatalf("with nothing suspended %d of %d hosted tasks run", len(everything), hosted)
	}
	// for is whether a task is for the target and for no other.
	only := func(declared task.Task, target string) bool {
		return len(declared.Scope.Targets) == 1 && declared.Scope.Targets[0] == target
	}
	for _, trial := range []struct {
		entry Suspension
		// kept are the tasks that must stay selected, and gone the tasks
		// that must leave the jobs.
		kept, gone func(task.Task) bool
		runners    []string
	}{
		{
			entry: Suspension{Role: role.MacOS},
			kept: func(d task.Task) bool {
				return d.Role != role.MacOS && !slices.Contains(d.Scope.Targets, catalog.MacOSTarget)
			},
			gone:    func(d task.Task) bool { return d.Role == role.MacOS },
			runners: []string{"ubuntu-26.04"},
		},
		{
			entry:   Suspension{Role: role.Linux},
			kept:    func(d task.Task) bool { return d.Role == role.MacOS && only(d, catalog.MacOSTarget) },
			gone:    func(d task.Task) bool { return d.Role == role.Linux },
			runners: []string{"xcode-27"},
		},
		{
			entry: Suspension{Target: catalog.LinuxTarget},
			kept: func(d task.Task) bool {
				return d.Scope.Shared || only(d, catalog.MacOSTarget) || only(d, catalog.AndroidTarget) || only(d, catalog.WasmTarget)
			},
			gone: func(d task.Task) bool {
				return strings.HasPrefix(d.Name, "sanitize.") || d.Name == "sdk.consumer.linux-x86_64"
			},
			runners: []string{"ubuntu-26.04", "xcode-27"},
		},
		{
			entry: Suspension{Target: catalog.MacOSTarget},
			kept:  func(d task.Task) bool { return !slices.Contains(d.Scope.Targets, catalog.MacOSTarget) },
			gone: func(d task.Task) bool {
				return strings.HasSuffix(d.Name, ".macos-arm64") && strings.HasPrefix(d.Name, "test.")
			},
			runners: []string{"ubuntu-26.04", "xcode-27"},
		},
		{
			entry:   Suspension{Target: catalog.AndroidTarget},
			kept:    func(d task.Task) bool { return !slices.Contains(d.Scope.Targets, catalog.AndroidTarget) },
			gone:    func(d task.Task) bool { return only(d, catalog.AndroidTarget) },
			runners: []string{"ubuntu-26.04", "xcode-27"},
		},
		{
			entry:   Suspension{Target: catalog.WasmTarget},
			kept:    func(d task.Task) bool { return !slices.Contains(d.Scope.Targets, catalog.WasmTarget) },
			gone:    func(d task.Task) bool { return only(d, catalog.WasmTarget) },
			runners: []string{"ubuntu-26.04", "xcode-27"},
		},
	} {
		name := trial.entry.Role + trial.entry.Target
		roots, selection := standing(t, tasks, nil, suspending(trial.entry))
		jobs, err := selection.Divide()
		if err != nil {
			t.Fatal(err)
		}
		owner := assigned(t, jobs)
		var runners []string
		for _, job := range jobs {
			if !slices.Contains(runners, job.Runner) {
				runners = append(runners, job.Runner)
			}
		}
		slices.Sort(runners)
		if !slices.Equal(runners, trial.runners) {
			t.Errorf("suspending %s: jobs run on %v, want %v", name, runners, trial.runners)
		}
		for _, declared := range tasks {
			if declared.Hardware != "" {
				continue
			}
			root := roots[declared.Name]
			if root.State == Blocked {
				t.Errorf("suspending %s blocks %s on a cold store: %+v", name, declared.Name, root)
			}
			if trial.kept(declared) && (root.State != Selected || owner[declared.Name] != everything[declared.Name]) {
				t.Errorf("suspending %s: %s is %s in job %q, was in %q", name, declared.Name, root.State, owner[declared.Name], everything[declared.Name])
			}
			if trial.gone(declared) && owner[declared.Name] != "" {
				t.Errorf("suspending %s: %s still runs in %s", name, declared.Name, owner[declared.Name])
			}
			// Whatever a job runs has its inputs produced in this run too.
			if owner[declared.Name] != "" {
				for _, need := range declared.Needs {
					if owner[need] == "" {
						t.Errorf("suspending %s: %s runs without its input %s", name, declared.Name, need)
					}
				}
			}
		}
		// A platform's package waits on its own target and on the Linux
		// role, where the run is planned and its tree checked. The release
		// for both platforms waits on either. The Mac runs a generator for
		// every target: while its role is suspended the Linux package also
		// waits until the store holds that product, as a warm store does.
		linuxRole, macRole := trial.entry.Role == role.Linux, trial.entry.Role == role.MacOS
		warm := map[string]bool{
			"sdk.package.linux": linuxRole || name == catalog.LinuxTarget,
			"sdk.package.macos": linuxRole || macRole || name == catalog.MacOSTarget,
		}
		warm["sdk.release"] = warm["sdk.package.linux"] || warm["sdk.package.macos"]
		cold := maps.Clone(warm)
		cold["sdk.package.linux"] = cold["sdk.package.linux"] || macRole
		releases, err := selection.Releases(catalog.Releases)
		if err != nil {
			t.Fatal(err)
		}
		_, stocked := standing(t, tasks, stored(tasks, "*"), suspending(trial.entry))
		reused, err := stocked.Releases(catalog.Releases)
		if err != nil {
			t.Fatal(err)
		}
		reproduced := false
		for index, release := range releases {
			held, known := cold[release.Name]
			if !known {
				t.Fatalf("the catalog releases %s, which this test does not judge", release.Name)
			}
			if (release.Held != "") != held {
				t.Errorf("suspending %s: on a cold store %s is held for %q", name, release.Name, release.Held)
			}
			if (reused[index].Held != "") != warm[release.Name] {
				t.Errorf("suspending %s: on a warm store %s is held for %q", name, release.Name, reused[index].Held)
			}
			reproduced = reproduced || roots[release.Name].State == Selected
		}
		if len(releases) != len(cold) {
			t.Errorf("suspending %s: the releases are %+v", name, releases)
		}
		// A run repeats what its selected releases read, and nothing of a
		// release it leaves out.
		reproduce, err := selection.Reproduce(catalog.Releases, nil)
		if err != nil {
			t.Fatal(err)
		}
		if reproduced != (len(reproduce) > 0) {
			t.Errorf("suspending %s: reproduction has %d jobs", name, len(reproduce))
		}
		repeated := assigned(t, reproduce)
		for _, release := range releases {
			if selected := roots[release.Name].State == Selected; selected != (repeated[release.Name] != "") {
				t.Errorf("suspending %s: %s is %s and repeats in %q", name, release.Name, roots[release.Name].State, repeated[release.Name])
			}
		}
		// A role's own checks follow the role, never a target it hosts.
		var checked []string
		for _, host := range selection.Available() {
			checked = append(checked, host.Role)
		}
		probes := selection.Probes()
		if trial.entry.Role != "" {
			if slices.Contains(checked, trial.entry.Role) || len(checked) != len(Runners)-1 ||
				len(probes) != 1 || probes[0].Role != trial.entry.Role || probes[0].Runner != Runners[trial.entry.Role] {
				t.Errorf("suspending %s: checks run on %v and probes are %+v", name, checked, probes)
			}
		} else if len(checked) != len(Runners) || len(probes) != 0 {
			t.Errorf("suspending %s: checks run on %v and probes are %+v", name, checked, probes)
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
	_, selection := standing(t, graph, stored(graph, "*"), Availability{Hosts: catalog.Hosts})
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
		"generate": "reproduce-macos-arm64", "library.macos": "reproduce-macos-arm64", "slice.macos": "reproduce-macos-arm64", "release": "reproduce-macos-arm64",
		"tool": "reproduce-linux-x86_64", "library.linux": "reproduce-linux-x86_64", "slice.linux": "reproduce-linux-x86_64",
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
	if owner = assigned(t, jobs); len(owner) != 1 || owner["library.linux"] != "reproduce-linux-x86_64" {
		t.Fatalf("one unrecorded product repeats %v", owner)
	}
	proven["library.linux"] = true
	if jobs, err = selection.Reproduce([]string{"release"}, proven); err != nil || len(jobs) != 0 {
		t.Fatalf("a fully recorded release repeats %+v, %v", jobs, err)
	}

	// What the run builds has no product to record yet: it is repeated
	// whatever the store is said to hold.
	_, selection = standing(t, graph, stored(graph, "generate", "tool", "library.linux", "slice.linux"), Availability{Hosts: catalog.Hosts})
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
// it reads, and nothing of another target: a platform's package is published
// while the other platform is suspended, and the release for both waits.
// The roles' own checks follow the roles, and a suspended role is only
// looked at.
func TestAReleaseIsHeldWhileACheckItRequiresIsOutstanding(t *testing.T) {
	graph := append(platforms(), scoped([]task.Task{
		{Name: "interchange.linux", Role: role.Linux, Needs: []string{"library.linux"},
			Scope: task.Scope{Targets: []string{catalog.LinuxTarget, catalog.AndroidTarget}}},
		{Name: "package.linux", Needs: []string{"slice.linux"}, Scope: task.Scope{Targets: []string{catalog.LinuxTarget}}},
		{Name: "package.macos", Needs: []string{"slice.macos"}, Scope: task.Scope{Targets: []string{catalog.MacOSTarget}}},
	})...)
	names := []string{"package.linux", "package.macos", "release"}
	decide := func(availability Availability, hits ...string) map[string]Release {
		t.Helper()
		_, selection := standing(t, graph, stored(graph, hits...), availability)
		releases, err := selection.Releases(names)
		if err != nil || len(releases) != len(names) {
			t.Fatalf("the releases are %+v, %v", releases, err)
		}
		decided := map[string]Release{}
		for index, release := range releases {
			if release.Name != names[index] {
				t.Fatalf("the releases are %+v", releases)
			}
			decided[release.Name] = release
		}
		return decided
	}
	// held checks which releases a run holds, and that each reason names
	// what it should.
	held := func(decided map[string]Release, want map[string]string) {
		t.Helper()
		for _, name := range names {
			reason, expected := decided[name].Held, want[name]
			if (reason == "") != (expected == "") || !strings.Contains(reason, expected) {
				t.Errorf("%s is held for %q, want %q", name, reason, expected)
			}
		}
	}

	// The lists are closed by the targets: the Linux package requires the
	// shared generator and the Android tool its library reads, and nothing
	// that is only the Mac's or only Android's.
	decided := decide(Availability{Hosts: catalog.Hosts}, "*")
	held(decided, nil)
	for name, want := range map[string]Release{
		"package.linux": {
			Targets: []string{catalog.LinuxTarget},
			Gates:   []string{"plan", "hygiene", "collider (ubuntu-26.04)"},
			Checks:  []string{"generate", "generated-check", "tool", "library.linux", "tests.linux", "slice.linux", "package.linux"},
			Inputs:  []string{"generate", "tool", "library.linux", "slice.linux", "package.linux"},
		},
		"package.macos": {
			Targets: []string{catalog.MacOSTarget},
			Gates:   []string{"plan", "hygiene", "collider (ubuntu-26.04)", "collider (xcode-27)"},
			Checks:  []string{"generate", "generated-check", "library.macos", "tests.macos", "slice.macos", "package.macos"},
			Inputs:  []string{"generate", "library.macos", "slice.macos", "package.macos"},
		},
		"release": {
			Targets: []string{catalog.LinuxTarget, catalog.MacOSTarget},
			Gates:   []string{"plan", "hygiene", "collider (ubuntu-26.04)", "collider (xcode-27)"},
			Checks: []string{"generate", "generated-check", "tool", "library.linux", "tests.linux", "slice.linux", "library.macos", "tests.macos", "slice.macos",
				"release", "package.linux", "package.macos"},
			Inputs: []string{"generate", "tool", "library.linux", "slice.linux", "library.macos", "slice.macos", "release"},
		},
	} {
		got := decided[name]
		if !slices.Equal(got.Targets, want.Targets) || !slices.Equal(got.Gates, want.Gates) || !slices.Equal(got.Checks, want.Checks) || !slices.Equal(got.Inputs, want.Inputs) {
			t.Errorf("%s requires %+v, want %+v", name, got, want)
		}
	}
	held(decide(suspending(Suspension{Target: catalog.WasmTarget}), "*"), nil)

	// A suspended platform holds its own package and the release for both.
	// The other platform's package is published: the generator a Mac runs is
	// stored under the key this revision derives.
	held(decide(suspending(Suspension{Role: role.MacOS}), "*"), map[string]string{
		"package.macos": "the macos-arm64 role is suspended: a reason",
		"release":       "the macos-arm64 role is suspended: a reason",
	})
	held(decide(suspending(Suspension{Target: catalog.MacOSTarget}), "*"), map[string]string{
		"package.macos": "macos-arm64 is suspended: a reason", "release": "macos-arm64 is suspended: a reason",
	})
	held(decide(suspending(Suspension{Target: catalog.LinuxTarget}), "*"), map[string]string{
		"package.linux": "linux-x86_64 is suspended: a reason", "release": "linux-x86_64 is suspended: a reason",
	})
	// Hygiene and the plan's own Collider check run on the Linux role, so
	// its suspension holds every release.
	held(decide(suspending(Suspension{Role: role.Linux}), "*"), map[string]string{
		"package.linux": "the linux-x86_64 role is suspended: a reason",
		"package.macos": "its gates need the role linux-x86_64: the linux-x86_64 role is suspended: a reason",
		"release":       "the linux-x86_64 role is suspended: a reason",
	})

	// A shared product the store lacks, on a suspended role, is outstanding
	// for every release. The products above it are stored and stand.
	var withoutGenerator []string
	for _, declared := range graph {
		if declared.Name != "generate" && declared.Name != "generated-check" {
			withoutGenerator = append(withoutGenerator, declared.Name)
		}
	}
	paused := suspending(Suspension{Role: role.MacOS})
	held(decide(paused, withoutGenerator...), map[string]string{
		"package.linux": "2 of its checks are outstanding, such as generate: the macos-arm64 role is suspended: a reason",
		"package.macos": "the macos-arm64 role is suspended: a reason",
		"release":       "the macos-arm64 role is suspended: a reason",
	})
	_, selection := standing(t, graph, stored(graph, withoutGenerator...), paused)
	if jobs, err := selection.Divide(); err != nil || len(jobs) != 0 {
		t.Fatalf("stored products above a missing input schedule %+v, %v", jobs, err)
	}

	// Android is none of these releases' targets. A check for Linux and
	// Android together needs both, so it is a check of a release for both,
	// and there is none. The Android tool the Linux library reads holds
	// nothing either, stored or produced as the library's input.
	android := suspending(Suspension{Target: catalog.AndroidTarget})
	for _, hits := range [][]string{{"*"}, nil} {
		held(decide(android, hits...), nil)
	}

	// A sweep fetches each release it may on the roles that host its
	// targets: a platform's package on its own role, the release for both on
	// each. A held release is no candidate, and a role left with none
	// fetches nothing.
	fetched := func(availability Availability) []Fetch {
		t.Helper()
		_, selection := standing(t, graph, stored(graph, "*"), availability)
		releases, err := selection.Releases(names)
		if err != nil {
			t.Fatal(err)
		}
		return selection.Fetches(releases)
	}
	linux, mac := Host{Role: role.Linux, Runner: "ubuntu-26.04"}, Host{Role: role.MacOS, Runner: "xcode-27"}
	for _, row := range []struct {
		availability Availability
		want         []Fetch
	}{
		{Availability{Hosts: catalog.Hosts}, []Fetch{{linux, "package.linux release"}, {mac, "package.macos release"}}},
		{suspending(Suspension{Role: role.MacOS}), []Fetch{{linux, "package.linux"}}},
		{suspending(Suspension{Target: catalog.MacOSTarget}), []Fetch{{linux, "package.linux"}}},
		{suspending(Suspension{Target: catalog.LinuxTarget}), []Fetch{{mac, "package.macos"}}},
		{suspending(Suspension{Role: role.Linux}), []Fetch{}},
	} {
		if got := fetched(row.availability); !slices.Equal(got, row.want) {
			t.Errorf("under %+v a sweep fetches %+v, want %+v", row.availability.Policy.Suspensions, got, row.want)
		}
	}

	_, selection = standing(t, graph, stored(graph, "*"), suspending(Suspension{Role: role.MacOS}))
	if hosts := selection.Available(); len(hosts) != 1 || hosts[0] != (Host{Role: role.Linux, Runner: "ubuntu-26.04"}) {
		t.Fatalf("with the Mac suspended checks run on %+v", hosts)
	}
	probes := selection.Probes()
	if len(probes) != 1 || probes[0] != (Probe{Host: Host{Role: role.MacOS, Runner: "xcode-27"}, Owner: "an owner", Reason: "a reason", Resume: "a condition"}) {
		t.Fatalf("with the Mac suspended the probes are %+v", probes)
	}
	_, selection = standing(t, graph, nil, Availability{Hosts: catalog.Hosts})
	if hosts, probes := selection.Available(), selection.Probes(); len(hosts) != 2 || hosts[0].Role != role.Linux || hosts[1].Role != role.MacOS || len(probes) != 0 {
		t.Fatalf("with nothing suspended checks run on %+v and probes are %+v", hosts, probes)
	}
	if _, err := selection.Releases([]string{"absent"}); err == nil {
		t.Fatal("a release the catalog lacks was decided")
	}
}
