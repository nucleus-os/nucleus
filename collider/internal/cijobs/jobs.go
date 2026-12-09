// Package cijobs divides the hosted tasks among the jobs of a CI run, from the
// task graph, so the workflow names no task and misses none.
package cijobs

import (
	"fmt"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Runners are the hosted runner labels of each role.
var Runners = map[string]string{role.Linux: "ubuntu-26.04", role.MacOS: "xcode-27"}

// A Job runs on one runner and builds one tree: the tasks of a role and group
// at one depth, where depth counts the role changes on a task's longest
// dependency path. Wave orders the jobs for a run that cannot await: a job
// runs after every job it reads products from.
type Job struct {
	Name   string `json:"name"`
	Role   string `json:"role"`
	Runner string `json:"runner"`
	Tasks  string `json:"tasks"`
	Wave   int    `json:"wave"`
}

// Divide places every task hosted CI runs in exactly one job, and returns the
// jobs with work: a task that is not a hit, as results, a dry-run plan of
// those tasks, report it.
func Divide(catalog []task.Task, results []plan.Result) ([]Job, error) {
	state := make(map[string]string, len(results))
	for _, result := range results {
		state[result.Task] = result.State
	}
	tasks := make(map[string]task.Task, len(catalog))
	depth := make(map[string]int, len(catalog))
	jobOf := make(map[string]string)
	jobs := make(map[string]*Job)
	var order []string
	for _, t := range catalog {
		tasks[t.Name] = t
		if t.Hardware != "" {
			continue
		}
		if _, ok := Runners[t.Role]; !ok {
			return nil, fmt.Errorf("%s: no hosted runner has role %s", t.Name, t.Role)
		}
		for _, need := range t.Needs {
			producer, ok := tasks[need]
			if !ok {
				return nil, fmt.Errorf("%s needs %s, which the catalog declares after it", t.Name, need)
			}
			if producer.Hardware != "" {
				return nil, fmt.Errorf("%s needs %s, which needs %s", t.Name, need, producer.Hardware)
			}
			step := depth[need]
			if producer.Role != t.Role {
				step++
			}
			depth[t.Name] = max(depth[t.Name], step)
		}
		name := t.Role
		if t.Group != "" {
			name += "-" + t.Group
		}
		if depth[t.Name] > 0 {
			name += "-" + strconv.Itoa(depth[t.Name])
		}
		jobOf[t.Name] = name
		job, ok := jobs[name]
		if !ok {
			job = &Job{Name: name, Role: t.Role, Runner: Runners[t.Role]}
			jobs[name] = job
			order = append(order, name)
		}
		job.Tasks = strings.TrimSpace(job.Tasks + " " + t.Name)
	}
	working := make(map[string]bool)
	for name, job := range jobs {
		for _, t := range strings.Fields(job.Tasks) {
			if state[t] != plan.StateHit {
				working[name] = true
			}
		}
	}
	// A job's wave follows every working job it reads from; jobs appear in
	// catalog order, so a job is placed after the jobs of its tasks' needs
	// unless the groups form a cycle.
	wave := make(map[string]int)
	var place func(name string, visiting map[string]bool) (int, error)
	place = func(name string, visiting map[string]bool) (int, error) {
		if wave[name] > 0 {
			return wave[name], nil
		}
		if visiting[name] {
			return 0, fmt.Errorf("the jobs read each other's products through %s", name)
		}
		visiting[name] = true
		defer delete(visiting, name)
		after := 0
		for _, t := range strings.Fields(jobs[name].Tasks) {
			for _, need := range tasks[t].Needs {
				producer := jobOf[need]
				if producer == name || !working[producer] {
					continue
				}
				placed, err := place(producer, visiting)
				if err != nil {
					return 0, err
				}
				after = max(after, placed)
			}
		}
		wave[name] = after + 1
		return wave[name], nil
	}
	var out []Job
	for _, name := range order {
		if !working[name] {
			continue
		}
		placed, err := place(name, map[string]bool{})
		if err != nil {
			return nil, err
		}
		job := *jobs[name]
		job.Wave = placed
		out = append(out, job)
	}
	slices.SortStableFunc(out, func(a, b Job) int { return a.Wave - b.Wave })
	return out, nil
}
