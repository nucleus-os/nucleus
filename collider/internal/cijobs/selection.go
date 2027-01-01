package cijobs

import (
	"fmt"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// A Selection is the hosted tasks of a run, which are all the catalog's but
// those that need hardware, with what the plan found for each.
type Selection struct {
	catalog []task.Task
	tasks   graph
	planned map[string]string
	// hosts names the role that verifies each target.
	hosts map[string]string
}

// Select validates the whole catalog against hosts, which names the role
// that hosts each target.
func Select(catalog []task.Task, results []plan.Result, hosts map[string]string) (*Selection, error) {
	tasks, err := index(catalog)
	if err != nil {
		return nil, err
	}
	for _, t := range catalog {
		if t.Hardware != "" {
			continue
		}
		if t.Scope.Shared == (len(t.Scope.Targets) > 0) {
			return nil, fmt.Errorf("%s declares no scope: a target set, or shared", t.Name)
		}
		for _, target := range t.Scope.Targets {
			if _, hosted := hosts[target]; !hosted {
				return nil, fmt.Errorf("%s is for %s, which no role hosts", t.Name, target)
			}
		}
	}
	return &Selection{catalog: catalog, tasks: tasks, planned: states(results), hosts: hosts}, nil
}

// Keyed checks that the plan decided every hosted task and that keys holds
// each one's key. Only a task that waits on an output no job has made yet has
// none. A job compares the keys it derives with those it is given and passes
// over one that is absent, so a key left out here would go unchecked.
func (s *Selection) Keyed(keys map[string]string) error {
	for _, t := range s.catalog {
		if t.Hardware != "" {
			continue
		}
		switch state := s.planned[t.Name]; state {
		case plan.StateHit, plan.StatePending:
			if keys[t.Name] == "" {
				return fmt.Errorf("the plan holds no key for %s", t.Name)
			}
		case plan.StateWaiting:
			if keys[t.Name] != "" {
				return fmt.Errorf("%s waits on an input and has a key", t.Name)
			}
		default:
			return fmt.Errorf("the plan decided nothing for %s (%q)", t.Name, state)
		}
	}
	return nil
}

// Divide names only work remaining after the full verified plan. Each
// job resolves the named tasks' dependencies again, without querying
// unrelated hits from the same group. A portable task belongs to the job of
// its first need that has a role, and every other job awaits it; one that
// reads no such task runs in the Linux role's main job, whose runners cost
// least. Each miss is assigned once, whichever tasks read it.
func (s *Selection) Divide() ([]Job, error) {
	return s.divide(func(owner task.Task) (string, string) {
		return cirun.System(owner.Role), purpose(owner)
	}, func(t task.Task) bool { return s.planned[t.Name] != plan.StateHit })
}

// Sweep names every product the store holds that claims to follow its key,
// in the jobs that build its tree. Each job executes its tasks again from
// stored inputs and compares what it wrote. Sweeps cover older products
// too, exposing inputs their keys do not name. A task with no stored
// product has nothing to compare.
func (s *Selection) Sweep() ([]Job, error) {
	return s.divide(func(owner task.Task) (string, string) {
		return reproduce, strings.TrimSpace(cirun.System(owner.Role) + " " + purpose(owner))
	}, func(t task.Task) bool { return s.planned[t.Name] == plan.StateHit })
}

// divide gathers the hosted tasks include accepts into jobs. named gives the
// workflow job of the task that places one, and its part of that job.
func (s *Selection) divide(named func(owner task.Task) (job, part string), include func(task.Task) bool) ([]Job, error) {
	jobs := make(map[string]*Job)
	var order []string
	for _, t := range s.catalog {
		if t.Hardware != "" {
			continue
		}
		if _, ok := Runners[t.Role]; t.Role != "" && !ok {
			return nil, fmt.Errorf("%s: no hosted runner has role %s", t.Name, t.Role)
		}
		if !include(t) {
			continue
		}
		owner := s.home(t)
		runner, ok := Runners[owner.Role]
		if !ok {
			return nil, fmt.Errorf("%s: no hosted runner runs it", t.Name)
		}
		workflow, part := named(owner)
		name := cirun.Named(workflow, part)
		job, ok := jobs[name]
		if !ok {
			job = &Job{
				Name: name, Part: part, Role: owner.Role, Runner: runner,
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

// purpose is what the job that runs owner does among its role's, and empty
// for a role with one job. Only Linux splits its work across machines, by
// build group. What no group claims is the SDK's packages, what only they
// read, and the portable tasks.
func purpose(owner task.Task) string {
	switch {
	case owner.Role != role.Linux:
		return ""
	case owner.Group == "":
		return "sdk"
	}
	return owner.Group
}

// reads are the named task and everything it reads, however deep.
func (s *Selection) reads(name string) map[string]bool {
	read := map[string]bool{}
	var visit func(string)
	visit = func(name string) {
		if read[name] {
			return
		}
		read[name] = true
		for _, need := range s.tasks[name].Needs {
			visit(need)
		}
	}
	visit(name)
	return read
}

// shipped are the tasks the releases read. What ships follows its key all
// the way down: a release that reads a task needing hardware, a measurement
// among them, fails.
func (s *Selection) shipped(releases []string) (map[string]bool, error) {
	read := map[string]bool{}
	for _, release := range releases {
		if _, ok := s.tasks[release]; !ok {
			return nil, fmt.Errorf("the catalog declares no %s", release)
		}
		for name := range s.reads(release) {
			if hardware := s.tasks[name].Hardware; hardware != "" {
				return nil, fmt.Errorf("%s reads %s, which needs %s", release, name, hardware)
			}
			read[name] = true
		}
	}
	return read, nil
}

// Reused names the stored products the releases read, in catalog order. Each
// owes a reproduction unless the store records one.
func (s *Selection) Reused(releases []string) ([]string, error) {
	read, err := s.shipped(releases)
	if err != nil {
		return nil, err
	}
	var reused []string
	for _, t := range s.catalog {
		if read[t.Name] && s.planned[t.Name] == plan.StateHit {
			reused = append(reused, t.Name)
		}
	}
	return reused, nil
}

// Reproduce names what a run repeats before anything it releases is
// published: on each role, the tasks the releases read that the run
// builds, and those it reuses whose reproduction the store does not record.
// A reproduction job executes them again on another runner, in another
// directory, beside the jobs that build them, and requires every output to
// match the product those jobs publish. It repeats its role's whole share,
// whatever becomes of the role's other tasks: a match is recorded for the
// product, so the next run owes it no repetition even when this one
// releases nothing. proven names the reused tasks whose record the store
// holds: the run that built such a product repeated it, and a run that
// stopped between publishing and repeating left none. A portable task
// repeats on the role that builds it.
func (s *Selection) Reproduce(releases []string, proven map[string]bool) ([]Job, error) {
	read, err := s.shipped(releases)
	if err != nil {
		return nil, err
	}
	var jobs []Job
	for _, t := range s.catalog {
		if !read[t.Name] {
			continue
		}
		if s.planned[t.Name] == plan.StateHit && proven[t.Name] {
			continue
		}
		owner := s.home(t).Role
		name := ReproduceJob(owner)
		runner, ok := Runners[owner]
		if !ok {
			return nil, fmt.Errorf("%s: no hosted runner runs it", t.Name)
		}
		at := slices.IndexFunc(jobs, func(job Job) bool { return job.Name == name })
		if at < 0 {
			at, jobs = len(jobs), append(jobs, Job{Name: name, Part: cirun.System(owner), Role: owner, Runner: runner})
		}
		jobs[at].Tasks = strings.TrimSpace(jobs[at].Tasks + " " + t.Name)
	}
	return jobs, nil
}

// Work says which job of the run each outstanding task is the work of: the
// one that builds a task the store lacks, and the one that repeats a task
// without a record of its reproduction.
type Work struct {
	needs           map[string][]string
	builds, repeats map[string]string
	// Unpublished says the attempt publishes nothing and repeats nothing, so
	// what its jobs built is known by their results alone.
	Unpublished bool
	// Testing records the protected push before the independent comparisons.
	Testing bool
}

// Work assigns what is outstanding for releases among the run's jobs.
func (s *Selection) Work(releases []string, proven map[string]bool) (Work, error) {
	building, err := s.Divide()
	if err != nil {
		return Work{}, err
	}
	repeating, err := s.Reproduce(releases, proven)
	if err != nil {
		return Work{}, err
	}
	owners := func(jobs []Job) map[string]string {
		owner := map[string]string{}
		for _, job := range jobs {
			for name := range strings.FieldsSeq(job.Tasks) {
				owner[name] = job.Name
			}
		}
		return owner
	}
	work := Work{needs: map[string][]string{}, builds: owners(building), repeats: owners(repeating)}
	for _, t := range s.catalog {
		work.needs[t.Name] = t.Needs
	}
	return work, nil
}

// reproduce is the workflow job that repeats products, in a qualification
// and in a sweep.
const reproduce = "reproduce"

// ReproduceJob names the job that repeats what a role's releases read.
func ReproduceJob(host string) string { return cirun.Named(reproduce, cirun.System(host)) }

// home is the task whose role and group t runs with: t itself, or for a
// portable task its first need that resolves to a role. A portable task
// that reads no such task runs on the Linux role.
func (s *Selection) home(t task.Task) task.Task {
	if found := s.resolved(t); found.Role != "" {
		return found
	}
	return task.Task{Role: role.Linux}
}

// resolved is the task t's role resolves through, or none.
func (s *Selection) resolved(t task.Task) task.Task {
	if t.Role != "" {
		return t
	}
	for _, need := range t.Needs {
		if found := s.resolved(s.tasks[need]); found.Role != "" {
			return found
		}
	}
	return task.Task{}
}

// A Host is a hosted role and the runner label that has it.
type Host struct {
	Role   string `json:"role"`
	Runner string `json:"runner"`
}

// The jobs of the verification workflow that check a revision and no task.
// The plan validates the whole graph and needs only a runner. Hygiene checks
// the tree with the Linux role's tools, and each role's own job tests
// Collider there.
const (
	PlanGate    = "plan"
	HygieneGate = "hygiene"
)

// A Release is something the catalog publishes outside the product store,
// with the closed list of what it requires, which follows from the targets
// the release is for.
type Release struct {
	Name string `json:"name"`
	// Targets are the targets it is for.
	Targets []string `json:"targets"`
	// Gates are the jobs it requires of the run: the plan, hygiene and
	// Collider's tests on the Linux role, where the run is planned, and
	// Collider's tests on each role that hosts one of its targets.
	Gates []string `json:"gates"`
	// Checks are the hosted tasks it requires, in catalog order: every task
	// for its targets and no other, every shared task, and everything it
	// reads.
	Checks []string `json:"checks"`
	// Inputs are the release and the tasks it reads, each of which is
	// executed twice alike before the release is published.
	Inputs []string `json:"inputs"`
}

// Releases lists what each release requires.
func (s *Selection) Releases(releases []string) ([]Release, error) {
	decided := make([]Release, 0, len(releases))
	for _, name := range releases {
		release, ok := s.tasks[name]
		if !ok {
			return nil, fmt.Errorf("the catalog declares no %s", name)
		}
		targets := release.Scope.Targets
		if len(targets) == 0 {
			return nil, fmt.Errorf("%s is released for no target", name)
		}
		decision := Release{Name: name, Targets: targets, Gates: []string{PlanGate, HygieneGate, cirun.CheckJob(role.Linux)}}
		for _, target := range targets {
			if gate := cirun.CheckJob(s.hosts[target]); !slices.Contains(decision.Gates, gate) {
				decision.Gates = append(decision.Gates, gate)
			}
		}
		reads := s.reads(name)
		for _, t := range s.catalog {
			if t.Hardware != "" {
				continue
			}
			// A task for several targets needs each of them, so it is a
			// check of a release for all of them and of no narrower one.
			own := len(t.Scope.Targets) > 0 && !slices.ContainsFunc(t.Scope.Targets, func(target string) bool {
				return !slices.Contains(targets, target)
			})
			if !own && !t.Scope.Shared && !reads[t.Name] {
				continue
			}
			decision.Checks = append(decision.Checks, t.Name)
			if reads[t.Name] {
				decision.Inputs = append(decision.Inputs, t.Name)
			}
		}
		decided = append(decided, decision)
	}
	return decided, nil
}

// A Fetch is a role and the releases a sweep retrieves on it.
type Fetch struct {
	Host
	// Releases names them, separated by spaces as a job's tasks are.
	Releases string `json:"releases"`
}

// Fetches are the releases each role retrieves as a consumer of the store
// does: every release for a target the role hosts. A role with none is left
// out.
func (s *Selection) Fetches(releases []Release) []Fetch {
	fetches := []Fetch{}
	for _, host := range Roles() {
		var names []string
		for _, release := range releases {
			if slices.ContainsFunc(release.Targets, func(target string) bool { return s.hosts[target] == host }) {
				names = append(names, release.Name)
			}
		}
		if len(names) > 0 {
			fetches = append(fetches, Fetch{Host: Host{Role: host, Runner: Runners[host]}, Releases: strings.Join(names, " ")})
		}
	}
	return fetches
}

// Roles are the hosted roles in name order.
func Roles() []string {
	roles := make([]string, 0, len(Runners))
	for name := range Runners {
		roles = append(roles, name)
	}
	slices.Sort(roles)
	return roles
}
