package cijobs

import (
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/devruntime"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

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
	jobs, err := Divide(graph, results)
	if err != nil {
		t.Fatal(err)
	}
	got := byName(jobs)
	want := map[string]Job{
		"linux-x86_64":       {Name: "linux-x86_64", Role: role.Linux, Runner: "ubuntu-26.04", Tasks: "skia.linux slice.linux consumer.linux"},
		"linux-x86_64-tests": {Name: "linux-x86_64-tests", Role: role.Linux, Runner: "ubuntu-26.04", Tasks: "tests.linux"},
		"macos-arm64":        {Name: "macos-arm64", Role: role.MacOS, Runner: "xcode-27", Tasks: "release"},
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
	if jobs, err := Divide(graph, results); err != nil || len(jobs) != 0 {
		t.Fatalf("an unchanged graph ran %+v, %v", jobs, err)
	}
	// Even when other tasks in its group have been verified, a leaf
	// miss needs a runner. Only the leaf's own closure is read again.
	results[3].State = plan.StatePending
	jobs, err = Divide(graph, results)
	if err != nil || len(jobs) != 1 || jobs[0].Tasks != "consumer.linux" {
		t.Fatalf("one leaf ran %+v, %v", jobs, err)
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
	jobs, err := Divide(tasks, results)
	if err != nil {
		t.Fatal(err)
	}
	placed := make(map[string]bool)
	for _, job := range jobs {
		for _, name := range strings.Fields(job.Tasks) {
			if placed[name] {
				t.Fatalf("%s is in two jobs", name)
			}
			placed[name] = true
		}
	}
	for _, task := range tasks {
		if !placed[task.Name] && task.Hardware == "" {
			t.Fatalf("%s is in no job", task.Name)
		}
	}
}

func TestRuntimeAssemblesBesideItsTrees(t *testing.T) {
	for _, config := range []framework.Configuration{framework.Release, framework.Debug} {
		t.Run(config.Name, func(t *testing.T) {
			tasks := catalog.Tasks(config)
			runtime := devruntime.Selection{Debug: config.Name == framework.Debug.Name}.Name()
			jobs, err := Divide(tasks, nil)
			if err != nil {
				t.Fatal(err)
			}
			owner := map[string]string{}
			for _, job := range jobs {
				for name := range strings.FieldsSeq(job.Tasks) {
					owner[name] = job.Name
				}
			}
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
				if strings.HasPrefix(task.Name, "benchmark.") && owner[task.Name] == owner[runtime] {
					t.Fatalf("%s competes with assembly", task.Name)
				}
				hits = append(hits, plan.Result{Task: task.Name, State: plan.StateHit})
			}
			jobs, err = Divide(tasks, hits)
			if err != nil || len(jobs) != 1 || jobs[0].Tasks != runtime {
				t.Fatalf("assembly alone scheduled %+v, %v", jobs, err)
			}
		})
	}
}

func TestBroadPublicationBudget(t *testing.T) {
	jobs, err := Divide(catalog.Tasks(framework.Release), nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := Budget(jobs); err != nil {
		t.Fatal(err)
	}
	total := 0
	for _, j := range jobs {
		if j.RequestsPerMinute <= 0 {
			t.Fatalf("starved publisher %s", j.Name)
		}
		total += j.RequestsPerMinute
	}
	if total > 1800 || total < 1800-2*len(jobs) {
		t.Fatalf("allocated %d requests/min", total)
	}
	t.Logf("%d publishers, %d requests/min", len(jobs), total)
}
