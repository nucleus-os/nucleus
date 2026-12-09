package cijobs

import (
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

func names(jobs []Job) map[string]Job {
	out := make(map[string]Job)
	for _, job := range jobs {
		out[job.Name] = job
	}
	return out
}

// Jobs follow role, group, and role changes; only jobs with work run, each
// after the working jobs it reads from.
func TestJobsDivideTheGraphAndRunOnlyWhatHasWork(t *testing.T) {
	graph := []task.Task{
		{Name: "skia.linux", Role: role.Linux},
		{Name: "tests.linux", Role: role.Linux, Group: "tests", Needs: []string{"skia.linux"}},
		{Name: "drm.linux", Role: role.Linux, Group: "tests", Needs: []string{"skia.linux"}, Hardware: "a GPU"},
		{Name: "sdk.macos", Role: role.MacOS, Needs: []string{"skia.linux"}},
		{Name: "consumer.linux", Role: role.Linux, Needs: []string{"sdk.macos"}},
	}
	missing := []plan.Result{
		{Task: "skia.linux", State: plan.StatePending}, {Task: "tests.linux", State: plan.StateWaiting},
		{Task: "sdk.macos", State: plan.StateWaiting}, {Task: "consumer.linux", State: plan.StateWaiting},
	}
	jobs, err := Divide(graph, missing)
	if err != nil {
		t.Fatal(err)
	}
	got := names(jobs)
	want := map[string]Job{
		"linux-x86_64":       {Name: "linux-x86_64", Role: role.Linux, Runner: "ubuntu-26.04", Tasks: "skia.linux", Wave: 1},
		"linux-x86_64-tests": {Name: "linux-x86_64-tests", Role: role.Linux, Runner: "ubuntu-26.04", Tasks: "tests.linux", Wave: 2},
		"macos-arm64-1":      {Name: "macos-arm64-1", Role: role.MacOS, Runner: "xcode-27", Tasks: "sdk.macos", Wave: 2},
		"linux-x86_64-2":     {Name: "linux-x86_64-2", Role: role.Linux, Runner: "ubuntu-26.04", Tasks: "consumer.linux", Wave: 3},
	}
	if len(got) != len(want) {
		t.Fatalf("got %+v", jobs)
	}
	for name, job := range want {
		if got[name] != job {
			t.Fatalf("job %s: got %+v, want %+v", name, got[name], job)
		}
	}
	// With Skia published, the jobs reading it no longer wait for it.
	missing[0].State = plan.StateHit
	jobs, err = Divide(graph, missing)
	if err != nil {
		t.Fatal(err)
	}
	got = names(jobs)
	if _, ok := got["linux-x86_64"]; ok || got["linux-x86_64-tests"].Wave != 1 || got["linux-x86_64-2"].Wave != 2 {
		t.Fatalf("got %+v", jobs)
	}
	// An unchanged graph runs no job.
	for index := range missing {
		missing[index].State = plan.StateHit
	}
	if jobs, err := Divide(graph, missing); err != nil || len(jobs) != 0 {
		t.Fatalf("got %+v, %v", jobs, err)
	}
}

// Every task of the catalog is hosted on a runner or names the hardware it
// needs, and the groups form no cycle.
func TestTheCatalogDividesIntoJobs(t *testing.T) {
	tasks := catalog.Tasks()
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
