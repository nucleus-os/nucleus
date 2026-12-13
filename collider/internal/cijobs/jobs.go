// Package cijobs divides the hosted tasks among the jobs of a CI run, from the
// task graph, so the workflow names no task and misses none.
package cijobs

import (
	"fmt"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Runners are the hosted runner labels of each role.
var Runners = map[string]string{role.Linux: "ubuntu-26.04", role.MacOS: "xcode-27"}

// A Job runs on one runner and builds one tree: the tasks of a role and
// group. Every job of a run starts at once; a job awaits the products of
// other jobs it reads.
type Job struct {
	Name              string `json:"name"`
	Role              string `json:"role"`
	Runner            string `json:"runner"`
	Tasks             string `json:"tasks"`
	RequestsPerMinute int    `json:"requestsPerMinute"`
}

// Divide names only work remaining after the full verified plan. Each
// job resolves the named tasks' dependencies again, without querying
// unrelated hits from the same group. A portable task belongs
// to the job of its first need that has a role, and every other job awaits
// it; one that reads no such task runs in the Linux role's main job, whose
// runners cost least.
func Divide(catalog []task.Task, results []plan.Result) ([]Job, error) {
	state := make(map[string]string, len(results))
	for _, result := range results {
		state[result.Task] = result.State
	}
	tasks := make(map[string]task.Task, len(catalog))
	for _, t := range catalog {
		tasks[t.Name] = t
		for _, need := range t.Needs {
			producer, ok := tasks[need]
			if !ok {
				return nil, fmt.Errorf("%s needs %s, which the catalog declares after it", t.Name, need)
			}
			if producer.Hardware != "" && t.Hardware == "" {
				return nil, fmt.Errorf("%s needs %s, which needs %s", t.Name, need, producer.Hardware)
			}
		}
	}
	// owner is the task whose role t runs on: t itself, or for a portable
	// task the first need that resolves to a role.
	var owner func(t task.Task) (task.Task, bool)
	owner = func(t task.Task) (task.Task, bool) {
		if t.Role != "" {
			return t, true
		}
		for _, need := range t.Needs {
			if found, ok := owner(tasks[need]); ok {
				return found, true
			}
		}
		return task.Task{}, false
	}
	home := func(t task.Task) task.Task {
		if found, ok := owner(t); ok {
			return found
		}
		return task.Task{Role: role.Linux}
	}
	jobs := make(map[string]*Job)
	var order []string
	for _, t := range catalog {
		if t.Hardware != "" {
			continue
		}
		owner := home(t)
		runner, ok := Runners[owner.Role]
		if !ok {
			return nil, fmt.Errorf("%s: no hosted runner has role %s", t.Name, owner.Role)
		}
		if state[t.Name] == plan.StateHit {
			continue
		}
		name := owner.Role
		if owner.Group != "" {
			name += "-" + owner.Group
		}
		job, ok := jobs[name]
		if !ok {
			job = &Job{
				Name: name, Role: owner.Role, Runner: runner,
			}
			jobs[name] = job
			order = append(order, name)
		}
		job.Tasks = strings.TrimSpace(job.Tasks + " " + t.Name)
	}
	var out []Job
	for _, name := range order {
		out = append(out, *jobs[name])
	}
	return out, nil
}

// Budget divides 90% of the observed 2,000 requests per minute among
// active publishers. Reserve half for common costs (waiting, reading
// proofs and shared prerequisites) and apportion the rest by tasks.
// A fixed share needs no shared credentials or cross-run coordination.
func Budget(jobs []Job) error {
	if len(jobs) == 0 {
		return nil
	}
	total := 0
	for _, j := range jobs {
		total += len(strings.Fields(j.Tasks))
	}
	if total == 0 || len(jobs) > 900 {
		return fmt.Errorf("cannot apportion product budget to %d jobs with %d tasks", len(jobs), total)
	}
	for i, j := range jobs {
		jobs[i].RequestsPerMinute = 900/len(jobs) + 900*len(strings.Fields(j.Tasks))/total
	}
	return nil
}
