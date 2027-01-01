package cijobs

import (
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/devruntime"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// selection selects graph. A graph a test writes says where a task runs and
// not what it is for, so each task is for its role's own machine, or shared
// when it runs anywhere.
func selection(graph []task.Task, results []plan.Result) (*Selection, error) {
	return Select(scoped(graph), results, catalog.Hosts)
}

func scoped(graph []task.Task) []task.Task {
	graph = slices.Clone(graph)
	for index, declared := range graph {
		switch {
		case declared.Scope.Shared || len(declared.Scope.Targets) > 0:
		case declared.Role == "":
			graph[index].Scope = task.Scope{Shared: true}
		default:
			graph[index].Scope = task.Scope{Targets: []string{declared.Role}}
		}
	}
	return graph
}

func divided(graph []task.Task, results []plan.Result) ([]Job, error) {
	selection, err := selection(graph, results)
	if err != nil {
		return nil, err
	}
	return selection.Divide()
}

// reproduced is what a run repeats when the store records the reproduction
// of every product the releases reuse.
func reproduced(graph []task.Task, results []plan.Result, releases []string) ([]Job, error) {
	selection, err := selection(graph, results)
	if err != nil {
		return nil, err
	}
	reused, err := selection.Reused(releases)
	if err != nil {
		return nil, err
	}
	proven := map[string]bool{}
	for _, name := range reused {
		proven[name] = true
	}
	return selection.Reproduce(releases, proven)
}

func swept(graph []task.Task, results []plan.Result) ([]Job, error) {
	selection, err := selection(graph, results)
	if err != nil {
		return nil, err
	}
	return selection.Sweep()
}

func byName(jobs []Job) map[string]Job {
	out := make(map[string]Job)
	for _, job := range jobs {
		out[job.Name] = job
	}
	return out
}

// Jobs follow role and group; a portable task runs with its first need's
// role; only jobs with work run.
func TestJobsDivideTheGraphAndRunOnlyWhatHasWork(t *testing.T) {
	graph := []task.Task{
		{Name: "skia.linux", Role: role.Linux},
		{Name: "skia.macos", Role: role.MacOS},
		{Name: "slice.linux", Needs: []string{"skia.linux"}},
		{Name: "consumer.linux", Role: role.Linux, Needs: []string{"slice.linux"}},
		{Name: "tests.linux", Role: role.Linux, Group: "tests", Needs: []string{"skia.linux"}},
		{Name: "drm.linux", Role: role.Linux, Group: "tests", Needs: []string{"skia.linux"}, Hardware: "a GPU"},
		{Name: "docs.macos", Role: role.MacOS, Needs: []string{"skia.macos"}},
		{Name: "release", Needs: []string{"docs.macos", "slice.linux"}},
	}
	results := []plan.Result{
		{Task: "skia.linux", State: plan.StatePending}, {Task: "skia.macos", State: plan.StateHit},
		{Task: "slice.linux", State: plan.StateWaiting}, {Task: "consumer.linux", State: plan.StateWaiting},
		{Task: "tests.linux", State: plan.StateWaiting}, {Task: "docs.macos", State: plan.StateHit},
		{Task: "release", State: plan.StateWaiting},
	}
	jobs, err := divided(graph, results)
	if err != nil {
		t.Fatal(err)
	}
	got := byName(jobs)
	want := map[string]Job{
		"linux (sdk)":   {Name: "linux (sdk)", Part: "sdk", Role: role.Linux, Runner: "ubuntu-26.04", Tasks: "skia.linux slice.linux consumer.linux"},
		"linux (tests)": {Name: "linux (tests)", Part: "tests", Role: role.Linux, Runner: "ubuntu-26.04", Tasks: "tests.linux"},
		"macos":         {Name: "macos", Role: role.MacOS, Runner: "xcode-27", Tasks: "release"},
	}
	if len(got) != len(want) {
		t.Fatalf("got %+v", jobs)
	}
	for name, job := range want {
		if got[name] != job {
			t.Fatalf("job %s: got %+v, want %+v", name, got[name], job)
		}
	}
	for index := range results {
		results[index].State = plan.StateHit
	}
	if jobs, err := divided(graph, results); err != nil || len(jobs) != 0 {
		t.Fatalf("an unchanged graph ran %+v, %v", jobs, err)
	}
	// Even when other tasks in its group have been verified, a leaf
	// miss needs a runner. Only the leaf's own closure is read again.
	results[3].State = plan.StatePending
	jobs, err = divided(graph, results)
	if err != nil || len(jobs) != 1 || jobs[0].Tasks != "consumer.linux" {
		t.Fatalf("one leaf ran %+v, %v", jobs, err)
	}
}

// A run repeats what it builds of the release, on the role that built it,
// and nothing the release does not read or the run did not build.
func TestReproductionRepeatsWhatTheRunBuildsOfTheRelease(t *testing.T) {
	graph := []task.Task{
		{Name: "skia.linux", Role: role.Linux},
		{Name: "skia.macos", Role: role.MacOS},
		{Name: "slice.linux", Needs: []string{"skia.linux"}},
		{Name: "consumer.linux", Role: role.Linux, Needs: []string{"slice.linux"}},
		{Name: "tests.linux", Role: role.Linux, Group: "tests", Needs: []string{"skia.linux"}},
		{Name: "library.macos", Role: role.MacOS, Group: "shipping", Needs: []string{"skia.macos"}},
		{Name: "docs.macos", Role: role.MacOS, Needs: []string{"library.macos"}},
		{Name: "release", Needs: []string{"docs.macos", "slice.linux"}},
	}
	results := []plan.Result{
		{Task: "skia.linux", State: plan.StatePending}, {Task: "skia.macos", State: plan.StateHit},
		{Task: "slice.linux", State: plan.StateWaiting}, {Task: "consumer.linux", State: plan.StateWaiting},
		{Task: "tests.linux", State: plan.StateWaiting}, {Task: "library.macos", State: plan.StatePending},
		{Task: "docs.macos", State: plan.StateWaiting}, {Task: "release", State: plan.StateWaiting},
	}
	jobs, err := reproduced(graph, results, []string{"release"})
	if err != nil {
		t.Fatal(err)
	}
	want := []Job{
		{Name: "reproduce (linux)", Part: "linux", Role: role.Linux, Runner: "ubuntu-26.04", Tasks: "skia.linux slice.linux"},
		{Name: "reproduce (macos)", Part: "macos", Role: role.MacOS, Runner: "xcode-27", Tasks: "library.macos docs.macos release"},
	}
	if !slices.Equal(jobs, want) {
		t.Fatalf("got %+v, want %+v", jobs, want)
	}
	for index := range results {
		results[index].State = plan.StateHit
	}
	if jobs, err := reproduced(graph, results, []string{"release"}); err != nil || len(jobs) != 0 {
		t.Fatalf("a run that built nothing repeats %+v, %v", jobs, err)
	}
	if _, err := reproduced(graph, results, []string{"absent"}); err == nil {
		t.Fatal("a release the catalog lacks divided into jobs")
	}
	// A measurement holds on no hosted runner: it names the hardware it
	// needs, and nothing hosted reads it.
	graph[0].Measures = true
	if _, err := reproduced(graph, results, []string{"release"}); err == nil || !strings.Contains(err.Error(), "names no hardware") {
		t.Fatalf("a measurement that names no hardware divided into jobs: %v", err)
	}
	graph[0].Hardware = "a machine of its own"
	if _, err := reproduced(graph, results, []string{"release"}); err == nil || !strings.Contains(err.Error(), "which needs a machine of its own") {
		t.Fatalf("a release that reads a measurement divided into jobs: %v", err)
	}
}

// A sweep repeats every hosted product the store holds, in the jobs that
// build it, and leaves out what it cannot compare: a task with no stored
// product and a task no hosted runner can run, a measurement among them.
func TestASweepRepeatsEveryStoredProductThatFollowsItsKey(t *testing.T) {
	graph := []task.Task{
		{Name: "skia.linux", Role: role.Linux},
		{Name: "library.linux", Role: role.Linux, Group: "tests", Needs: []string{"skia.linux"}},
		{Name: "lane.linux", Role: role.Linux, Group: "tests", Needs: []string{"library.linux"}},
		{Name: "benchmark.linux", Role: role.Linux, Group: "tests", Needs: []string{"library.linux"}, Measures: true, Hardware: "a machine of its own"},
		{Name: "seat.linux", Role: role.Linux, Group: "tests", Hardware: "a seat"},
		{Name: "library.macos", Role: role.MacOS, Group: "shipping"},
		{Name: "unbuilt.macos", Role: role.MacOS, Needs: []string{"library.macos"}},
	}
	results := []plan.Result{
		{Task: "skia.linux", State: plan.StateHit}, {Task: "library.linux", State: plan.StateHit},
		{Task: "lane.linux", State: plan.StateHit}, {Task: "benchmark.linux", State: plan.StateHit},
		{Task: "seat.linux", State: plan.StateHit}, {Task: "library.macos", State: plan.StateHit},
		{Task: "unbuilt.macos", State: plan.StatePending},
	}
	jobs, err := swept(graph, results)
	if err != nil {
		t.Fatal(err)
	}
	want := []Job{
		{Name: "reproduce (linux sdk)", Part: "linux sdk", Role: role.Linux, Runner: "ubuntu-26.04", Tasks: "skia.linux"},
		{Name: "reproduce (linux tests)", Part: "linux tests", Role: role.Linux, Runner: "ubuntu-26.04", Tasks: "library.linux lane.linux"},
		{Name: "reproduce (macos)", Part: "macos", Role: role.MacOS, Runner: "xcode-27", Tasks: "library.macos"},
	}
	if !slices.Equal(jobs, want) {
		t.Fatalf("got %+v, want %+v", jobs, want)
	}
}

// A cold run repeats every task its releases read exactly once, on a
// hosted runner of each role.
func TestTheReleaseDividesIntoReproductions(t *testing.T) {
	tasks := catalog.Tasks(framework.Release)
	jobs, err := reproduced(tasks, nil, catalog.Releases)
	if err != nil {
		t.Fatal(err)
	}
	needs := map[string][]string{}
	for _, task := range tasks {
		needs[task.Name] = task.Needs
	}
	read := map[string]bool{}
	var visit func(string)
	visit = func(name string) {
		if !read[name] {
			read[name] = true
			for _, need := range needs[name] {
				visit(need)
			}
		}
	}
	for _, release := range catalog.Releases {
		visit(release)
	}
	placed := map[string]bool{}
	for _, job := range jobs {
		if Runners[job.Role] != job.Runner || job.Name != ReproduceJob(job.Role) {
			t.Fatalf("job %+v", job)
		}
		for name := range strings.FieldsSeq(job.Tasks) {
			if placed[name] || !read[name] {
				t.Fatalf("%s is repeated twice or is no part of the release", name)
			}
			placed[name] = true
		}
	}
	// All three native roles supply products.
	if len(placed) != len(read) || len(jobs) != 3 {
		t.Fatalf("%d jobs repeat %d of the release's %d tasks", len(jobs), len(placed), len(read))
	}
}

// Every task of the catalog lands in exactly one job, or names the hardware
// it needs.
func TestTheCatalogDividesIntoJobs(t *testing.T) {
	tasks := catalog.Tasks(framework.Release)
	var results []plan.Result
	for _, t := range tasks {
		results = append(results, plan.Result{Task: t.Name, State: plan.StatePending})
	}
	jobs, err := divided(tasks, results)
	if err != nil {
		t.Fatal(err)
	}
	placed := make(map[string]bool)
	owners := map[string]string{}
	for _, job := range jobs {
		for _, name := range strings.Fields(job.Tasks) {
			if placed[name] {
				t.Fatalf("%s is in two jobs", name)
			}
			placed[name] = true
			owners[name] = job.Name
		}
	}
	for _, task := range tasks {
		if !placed[task.Name] && task.Hardware == "" {
			t.Fatalf("%s is in no job", task.Name)
		}
	}
	// Each platform's package is assembled in the job that builds what it
	// packs. Joining them is a delivery's, so no job waits for them all.
	for name, want := range map[string]string{
		catalog.SDKRelease:    "",
		"sdk.package.android": owners["android.distribution"],
		"sdk.package.web":     owners["web.distribution"],
	} {
		if owners[name] != want {
			t.Errorf("%s belongs to %s, want %s", name, owners[name], want)
		}
	}
	for _, name := range []string{"framework.BitmeadowUI.sdk.windows-x86_64", "sdk.slice.windows", "sdk.surface.windows-x86_64", "sdk.release-check.windows-x86_64"} {
		if owners[name] != "windows" {
			t.Errorf("%s belongs to %s, want the Windows job", name, owners[name])
		}
	}
	if got := owners["framework.BitmeadowUI.release.windows-x86_64"]; got != "windows" {
		t.Errorf("Windows release BitmeadowUI belongs to %s, want the Windows job", got)
	}
}

// A sweep of a full store repeats every hosted task exactly once, and no
// task's key reads a measurement.
func TestTheCatalogDividesIntoASweep(t *testing.T) {
	tasks := catalog.Tasks(framework.Release)
	var results []plan.Result
	measures := map[string]bool{}
	for _, t := range tasks {
		results = append(results, plan.Result{Task: t.Name, State: plan.StateHit})
		measures[t.Name] = t.Measures
	}
	jobs, err := swept(tasks, results)
	if err != nil {
		t.Fatal(err)
	}
	placed := make(map[string]bool)
	for _, job := range jobs {
		if Runners[job.Role] != job.Runner || !strings.HasPrefix(job.Name, "reproduce ("+cirun.System(job.Role)) {
			t.Fatalf("job %+v", job)
		}
		for name := range strings.FieldsSeq(job.Tasks) {
			if placed[name] {
				t.Fatalf("%s is in two jobs", name)
			}
			placed[name] = true
		}
	}
	for _, task := range tasks {
		if placed[task.Name] == (task.Hardware != "") {
			t.Fatalf("%s: repeated %v, needs %q", task.Name, placed[task.Name], task.Hardware)
		}
		for _, need := range task.Needs {
			if measures[need] {
				t.Fatalf("%s reads the measurement %s", task.Name, need)
			}
		}
	}
}

func TestRuntimeAssemblesBesideItsTrees(t *testing.T) {
	for _, config := range []framework.Configuration{framework.Release, framework.Debug} {
		t.Run(config.Name, func(t *testing.T) {
			tasks := catalog.Tasks(config)
			selection := devruntime.Selection{Debug: config.Name == framework.Debug.Name}
			jobs, err := divided(tasks, nil)
			if err != nil {
				t.Fatal(err)
			}
			owner := map[string]string{}
			for _, job := range jobs {
				for name := range strings.FieldsSeq(job.Tasks) {
					owner[name] = job.Name
				}
			}
			for _, runtime := range []string{selection.Name(), selection.ShellName()} {
				if owner[runtime] == "" {
					t.Fatalf("no job assembles %s", runtime)
				}
				var hits []plan.Result
				for _, task := range tasks {
					if task.Name == runtime {
						for _, tree := range task.Needs {
							if owner[tree] != owner[runtime] {
								t.Fatalf("%s in %s needs %s from %s", runtime, owner[runtime], tree, owner[tree])
							}
						}
						continue
					}
					hits = append(hits, plan.Result{Task: task.Name, State: plan.StateHit})
				}
				jobs, err = divided(tasks, hits)
				if err != nil || len(jobs) != 1 || jobs[0].Tasks != runtime {
					t.Fatalf("assembly alone scheduled %+v, %v", jobs, err)
				}
			}
		})
	}
}

func TestBroadPublicationBudget(t *testing.T) {
	jobs, err := divided(catalog.Tasks(framework.Release), nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := Budget(jobs, catalog.Tasks(framework.Release)); err != nil {
		t.Fatal(err)
	}
	total := 0
	mac := 0
	for _, j := range jobs {
		t.Logf("%s: %d tasks, %d shared, %d starts/minute", j.Name, len(strings.Fields(j.Tasks)), len(strings.Fields(j.Shared)), j.RequestsPerMinute)
		if j.Role == role.MacOS {
			mac++
		}
		if j.RequestsPerMinute <= 0 {
			t.Fatalf("starved publisher %s", j.Name)
		}
		total += j.RequestsPerMinute
	}
	if mac != 1 {
		t.Fatalf("expected one macOS product job, got %d", mac)
	}
	if total > 1800 || total < 1800-2*len(jobs) {
		t.Fatalf("allocated %d requests/min", total)
	}
	t.Logf("%d publishers, %d requests/min", len(jobs), total)
}

// No hosted job measures. The benchmark programs are still built there, so
// a machine that measures fetches them.
func TestHostedJobsBuildTheBenchmarksAndMeasureNone(t *testing.T) {
	for _, config := range []framework.Configuration{framework.Release, framework.Debug} {
		tasks := catalog.Tasks(config)
		jobs, err := divided(tasks, nil)
		if err != nil {
			t.Fatal(err)
		}
		owner := map[string]string{}
		for _, job := range jobs {
			for name := range strings.FieldsSeq(job.Tasks) {
				owner[name] = job.Name
			}
		}
		measurements := 0
		for _, item := range tasks {
			if !item.Measures {
				continue
			}
			measurements++
			if owner[item.Name] != "" {
				t.Fatalf("%s measures %s", owner[item.Name], item.Name)
			}
		}
		if measurements == 0 {
			t.Fatal("the catalog declares no measurement")
		}
		for _, program := range []string{"HeadlessBenchmarks", "LinuxBenchmarks", "WaylandBenchmarks", "WaylandShmProbe"} {
			name := "framework." + program + ".release.linux-x86_64"
			if owner[name] == "" {
				t.Fatalf("no job builds %s", name)
			}
		}
	}
}

func TestReadsAndReturnedCapacity(t *testing.T) {
	catalog := []task.Task{
		{Name: "base"}, {Name: "left", Needs: []string{"base"}},
		{Name: "right", Needs: []string{"base"}},
		{Name: "reader", Needs: []string{"left", "right"}},
		{Name: "writer"},
	}
	jobs := []Job{{Name: "read", Tasks: "reader"}, {Name: "write", Tasks: "writer"}}
	if err := Budget(jobs, catalog); err != nil {
		t.Fatal(err)
	}
	// The shared base contributes only one lookup.
	if jobs[0].RequestsPerMinute != 30+1740*(6+3*3)/(12+3*3) || jobs[1].RequestsPerMinute != 30+1740*6/(12+3*3) {
		t.Fatalf("unexpected allocation %+v", jobs)
	}
	shares := map[string]int{"a": 300, "b": 400, "c": 500, "d": 600}
	// The two active runners learn about different completions first.
	for mask := 0; mask < 16; mask++ {
		total := 0
		for i, name := range []string{"a", "b"} {
			done := map[string]bool{"c": mask&(1<<(2*i)) != 0, "d": mask&(2<<(2*i)) != 0}
			rate, err := Rate(shares, name, done)
			if err != nil || rate < shares[name] {
				t.Fatalf("%s got %d: %v", name, rate, err)
			}
			total += rate
		}
		if total > RegistryLimit || mask == 15 && total < RegistryLimit-1 {
			t.Fatalf("mask %d allocated %d", mask, total)
		}
	}
	for _, invalid := range []map[string]int{{"b": 1}, {"a": 0}, {"a": 900, "b": 901}} {
		if _, err := Rate(invalid, "a", nil); err == nil {
			t.Fatalf("accepted %v", invalid)
		}
	}
}

func TestPeerDemandIncludesTransitiveProducersOnlyOnce(t *testing.T) {
	catalog := []task.Task{
		{Name: "cached"}, {Name: "base", Needs: []string{"cached"}},
		{Name: "lib", Needs: []string{"base"}}, {Name: "local"},
		{Name: "read", Needs: []string{"lib", "base"}},
	}
	jobs := []Job{{Name: "producer", Tasks: "base lib local"}, {Name: "consumer", Tasks: "read"}}
	if err := Budget(jobs, catalog); err != nil {
		t.Fatal(err)
	}
	if jobs[0].Shared != "base lib" || jobs[1].Shared != "base lib" {
		t.Fatalf("wrong shared products: %+v", jobs)
	}
	// What the run joins afterwards leaves the job that builds it, though
	// no other job reads it, and one the store holds is no job's to share.
	if err := Budget(jobs, catalog, "local", "cached"); err != nil {
		t.Fatal(err)
	}
	if jobs[0].Shared != "base lib local" || jobs[1].Shared != "base lib" {
		t.Fatalf("wrong products for the join: %+v", jobs)
	}
	const reads = 6 + 3 + 2*12
	if jobs[1].RequestsPerMinute != 30+1740*reads/(reads+3*6+3) {
		t.Fatalf("wrong peer demand: %+v", jobs)
	}
}
