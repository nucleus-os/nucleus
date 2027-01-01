// Package cijobs divides the hosted tasks among the jobs of a CI run, from the
// task graph, so the workflow names no task and misses none.
package cijobs

import (
	"fmt"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Runners are the hosted runner labels of each role.
var Runners = map[string]string{role.Linux: "ubuntu-26.04", role.MacOS: "xcode-27", role.Windows: "windows-2025-vs2026"}

// A Job runs on one runner and builds one tree: the tasks of a role and
// group. Every job of a run starts at once; a job awaits the products of
// other jobs it reads.
type Job struct {
	// Name is the job's name in the run, and Part the value that names it
	// in its workflow's matrix, empty for a job that is in none.
	Name              string `json:"name"`
	Part              string `json:"part"`
	Role              string `json:"role"`
	Runner            string `json:"runner"`
	Tasks             string `json:"tasks"`
	Shared            string `json:"shared"`
	RequestsPerMinute int    `json:"requestsPerMinute"`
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
// before its consumers, none a hosted task reads needs hardware, and every
// measurement names the hardware it needs. A hosted runner shares its
// machine, so what one measures judges no change: only a pass that holds on
// any machine is a hosted task.
func index(catalog []task.Task) (graph, error) {
	tasks := make(graph, len(catalog))
	for _, t := range catalog {
		if _, exists := tasks[t.Name]; exists {
			return nil, fmt.Errorf("duplicate task %s", t.Name)
		}
		if t.Measures && t.Hardware == "" {
			return nil, fmt.Errorf("%s is a measurement and names no hardware it needs", t.Name)
		}
		for _, need := range t.Needs {
			producer, ok := tasks[need]
			if !ok {
				return nil, fmt.Errorf("%s needs %s, which the catalog declares after it", t.Name, need)
			}
			if producer.Hardware != "" && t.Hardware == "" {
				return nil, fmt.Errorf("%s needs %s, which needs %s", t.Name, need, producer.Hardware)
			}
		}
		tasks[t.Name] = t
	}
	return tasks, nil
}

// Budget estimates starts from the job's distinct reads and writes. The
// plan distinguishes existing hits from products a peer must still publish.
// Mark every such producer, including its transitive prerequisites, and what
// the run reads of its jobs once they have ended, which joined names.
func Budget(jobs []Job, catalog []task.Task, joined ...string) error {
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
	for _, name := range joined {
		shared[name] = true
	}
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
