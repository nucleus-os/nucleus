// Package cijobs divides the hosted tasks among the jobs of a CI run, from the
// task graph, so the workflow names no task and misses none.
package cijobs

import (
	"fmt"
	"slices"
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
	Shared            string `json:"shared"`
	RequestsPerMinute int    `json:"requestsPerMinute"`
}

// Divide names only work remaining after the full verified plan. Each
// job resolves the named tasks' dependencies again, without querying
// unrelated hits from the same group. A portable task belongs
// to the job of its first need that has a role, and every other job awaits
// it; one that reads no such task runs in the Linux role's main job, whose
// runners cost least.
func Divide(catalog []task.Task, results []plan.Result) ([]Job, error) {
	state := states(results)
	tasks, err := index(catalog)
	if err != nil {
		return nil, err
	}
	return tasks.divide(catalog, "", func(t task.Task) bool { return state[t.Name] != plan.StateHit })
}

// Sweep names every hosted product the store holds that claims to follow
// its key, in the jobs that build its tree. Each job executes its tasks
// again from stored inputs and compares what it wrote. A push repeats only
// what it builds, so only a sweep rebuilds a product long after its inputs
// were fixed and finds an input its key does not name. A task with no
// stored product has nothing to compare, and a measurement follows no key.
func Sweep(catalog []task.Task, results []plan.Result) ([]Job, error) {
	state := states(results)
	tasks, err := index(catalog)
	if err != nil {
		return nil, err
	}
	return tasks.divide(catalog, "reproduce-", func(t task.Task) bool {
		return state[t.Name] == plan.StateHit && !t.Measures
	})
}

// divide gathers the hosted tasks include accepts into one job for each
// role and group, named prefix and then both.
func (tasks graph) divide(catalog []task.Task, prefix string, include func(task.Task) bool) ([]Job, error) {
	jobs := make(map[string]*Job)
	var order []string
	for _, t := range catalog {
		if t.Hardware != "" {
			continue
		}
		owner := tasks.home(t)
		runner, ok := Runners[owner.Role]
		if !ok {
			return nil, fmt.Errorf("%s: no hosted runner has role %s", t.Name, owner.Role)
		}
		if !include(t) {
			continue
		}
		name := prefix + owner.Role
		// A release and its tests share one macOS toolchain. Keep them
		// on one runner so neither waits in a second capacity queue.
		if owner.Group != "" && !(owner.Role == role.MacOS && owner.Group == "tests") {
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

// Reproduce names what a run repeats before anything it releases is
// published: on each role, the tasks the releases read that the run builds.
// A reproduction job executes them again on another runner, in another
// directory, and requires every output to match the product the run
// published. A hit was repeated by the run that built it. A portable task
// repeats on the role that built it.
func Reproduce(catalog []task.Task, results []plan.Result, releases []string) ([]Job, error) {
	state := states(results)
	tasks, err := index(catalog)
	if err != nil {
		return nil, err
	}
	read := map[string]string{}
	var visit func(name, release string)
	visit = func(name, release string) {
		if read[name] != "" {
			return
		}
		read[name] = release
		for _, need := range tasks[name].Needs {
			visit(need, release)
		}
	}
	for _, release := range releases {
		if _, ok := tasks[release]; !ok {
			return nil, fmt.Errorf("the catalog declares no %s", release)
		}
		visit(release, release)
	}
	var jobs []Job
	for _, t := range catalog {
		release := read[t.Name]
		if release == "" {
			continue
		}
		// What ships follows its key all the way down.
		if t.Hardware != "" {
			return nil, fmt.Errorf("%s reads %s, which needs %s", release, t.Name, t.Hardware)
		}
		if t.Measures {
			return nil, fmt.Errorf("%s reads %s, which is a measurement", release, t.Name)
		}
		if state[t.Name] == plan.StateHit {
			continue
		}
		owner := tasks.home(t).Role
		runner, ok := Runners[owner]
		if !ok {
			return nil, fmt.Errorf("%s: no hosted runner has role %s", t.Name, owner)
		}
		at := slices.IndexFunc(jobs, func(job Job) bool { return job.Role == owner })
		if at < 0 {
			at, jobs = len(jobs), append(jobs, Job{Name: "reproduce-" + owner, Role: owner, Runner: runner})
		}
		jobs[at].Tasks = strings.TrimSpace(jobs[at].Tasks + " " + t.Name)
	}
	return jobs, nil
}

// states are the planned states of a run's tasks.
func states(results []plan.Result) map[string]string {
	state := make(map[string]string, len(results))
	for _, result := range results {
		state[result.Task] = result.State
	}
	return state
}

// graph is a catalog by task name.
type graph map[string]task.Task

// index checks that hosted CI can order catalog: every producer comes
// before its consumers, and none a hosted task reads needs hardware.
func index(catalog []task.Task) (graph, error) {
	tasks := make(graph, len(catalog))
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
	return tasks, nil
}

// home is the task whose role t runs on: t itself, or for a portable task
// its first need that resolves to a role. A portable task that reads no
// such task runs on the Linux role.
func (tasks graph) home(t task.Task) task.Task {
	if t.Role != "" {
		return t
	}
	for _, need := range t.Needs {
		if found := tasks.home(tasks[need]); found.Name != "" {
			return found
		}
	}
	return task.Task{Role: role.Linux}
}

// Budget estimates starts from the job's distinct reads and writes. The
// plan distinguishes existing hits from products a peer must still publish.
// Mark every such producer, including its transitive prerequisites.
func Budget(jobs []Job, catalog []task.Task) error {
	if len(jobs) == 0 {
		return nil
	}
	needs := make(map[string][]string, len(catalog))
	for _, t := range catalog {
		needs[t.Name] = t.Needs
	}
	owner := map[string]string{}
	for _, job := range jobs {
		for name := range strings.FieldsSeq(job.Tasks) {
			owner[name] = job.Name
		}
	}
	shared := map[string]bool{}
	imports := make([]map[string]bool, len(jobs))
	total := 0
	for i, job := range jobs {
		seen := map[string]bool{}
		imports[i] = map[string]bool{}
		var visit func(string)
		visit = func(name string) {
			if seen[name] {
				return
			}
			seen[name] = true
			for _, dep := range needs[name] {
				visit(dep)
			}
		}
		roots := strings.Fields(job.Tasks)
		if len(roots) == 0 {
			return fmt.Errorf("publisher %s has no tasks", job.Name)
		}
		for _, name := range roots {
			visit(name)
		}
		// The signed result costs one lookup and a tag check/write,
		// plus about three blob operations on the broad workload. A
		// reader looks up the result and may follow a blob redirect.
		const publish, read = 6, 3
		cost := publish*len(roots) + read*(len(seen)-len(roots))
		for name := range seen {
			if producer, ok := owner[name]; ok && producer != job.Name {
				shared[name] = true
				imports[i][name] = true
				// Budget the same twelve starts per pending peer input as
				// before single-read results. Polls, failure checks and the
				// burst of reads after publication compete for these turns.
				cost += 12 - read
			}
		}
		jobs[i].RequestsPerMinute = cost
		total += cost
	}
	// Preserve a baseline for polling and retries even on small jobs.
	const reserve = 30
	if reserve*len(jobs) > RegistryLimit {
		return fmt.Errorf("too many publishers: %d", len(jobs))
	}
	for i := range jobs {
		var priority []string
		// Both ends need registry turns. A delayed consumer can spend
		// several minutes polling a product that is already available.
		for _, t := range catalog {
			if imports[i][t.Name] || (owner[t.Name] == jobs[i].Name && shared[t.Name]) {
				priority = append(priority, t.Name)
			}
		}
		jobs[i].Shared = strings.Join(priority, " ")
		jobs[i].RequestsPerMinute = reserve + (RegistryLimit-reserve*len(jobs))*jobs[i].RequestsPerMinute/total
	}
	return nil
}

// RegistryLimit leaves headroom below the observed 2,000 starts per minute.
const RegistryLimit = 1800

// Rate divides returned capacity among the remaining initial shares.
// Different snapshots are safe: a lagging observer can only grant itself
// less than its share with all finished jobs removed.
func Rate(shares map[string]int, name string, finished map[string]bool) (int, error) {
	total, active := 0, 0
	for job, rate := range shares {
		if rate < 1 || rate > RegistryLimit {
			return 0, fmt.Errorf("invalid registry share for %q", job)
		}
		total += rate
		if !finished[job] {
			active += rate
		}
	}
	if total > RegistryLimit || shares[name] == 0 || finished[name] {
		return 0, fmt.Errorf("invalid registry allocation for %q", name)
	}
	return shares[name] * total / active, nil
}
