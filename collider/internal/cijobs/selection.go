package cijobs

import (
	"fmt"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// What a run does about a hosted task.
const (
	// Selected: the run verifies it, by a stored product or by producing it.
	Selected = "selected"
	// Suspended: the policy takes its target or its role out of the run.
	// It stays outstanding however warm the store is: a product the store
	// holds was verified for its key, not by this run's target checks.
	Suspended = "suspended"
	// Blocked: it reads a product the store lacks and no available role
	// produces.
	Blocked = "blocked"
)

// A Root is a hosted task and what the run does about it. Every hosted task
// is one: each is verified for its own scope, so a check that another task
// happens to read still runs when that task is suspended.
type Root struct {
	Task  string `json:"task"`
	State string `json:"state"`
	// Path leads from a blocked task through its needs to the producer the
	// run cannot have.
	Path   []string `json:"path,omitempty"`
	Reason string   `json:"reason,omitempty"`
}

// Coverage is what a run verifies of the hosted catalog and what it leaves
// outstanding, with the suspensions that decided it.
type Coverage struct {
	Suspensions []Suspension `json:"suspensions"`
	Selected    int          `json:"selected"`
	Suspended   []Root       `json:"suspended"`
	Blocked     []Root       `json:"blocked"`
}

// A Selection is the hosted tasks a run verifies under an availability: the
// closures of the tasks whose scope and role are available and whose every
// missing input an available role can produce.
type Selection struct {
	catalog []task.Task
	tasks   graph
	planned map[string]string
	policy  Policy
	// paused are the suspended roles, and halted the suspended targets with
	// the targets a suspended role hosts.
	paused, halted map[string]Suspension
	// hosts names the role that verifies each target.
	hosts map[string]string
	roots map[string]Root
	// needed are the selected tasks and everything they read.
	needed map[string]bool
}

// Select validates the whole catalog, then decides each hosted task. The
// graph is checked before any suspension applies, so a fault behind a
// suspended target still fails the plan. A suspended target's task leaves
// the run unless a selected task reads it, and then it is produced as that
// task's input. A role's suspension takes its tasks and the targets it
// hosts. A stored product serves whoever reads it, whatever is suspended. A
// missing product only an unavailable role produces blocks its consumers.
func Select(catalog []task.Task, results []plan.Result, availability Availability) (*Selection, error) {
	tasks, err := index(catalog)
	if err != nil {
		return nil, err
	}
	selection := &Selection{
		catalog: catalog, tasks: tasks, planned: states(results), policy: availability.Policy,
		paused: map[string]Suspension{}, halted: map[string]Suspension{}, hosts: availability.Hosts,
		roots: map[string]Root{}, needed: map[string]bool{},
	}
	for _, entry := range availability.Policy.Suspensions {
		if entry.Role != "" {
			selection.paused[entry.Role] = entry
		} else {
			selection.halted[entry.Target] = entry
		}
	}
	for target, host := range availability.Hosts {
		if entry, paused := selection.paused[host]; paused {
			selection.halted[target] = entry
		}
	}
	// lacking is, for each task the run cannot have, the path to the
	// producer that stops it and why. The catalog lists producers first.
	type obstacle struct {
		path   []string
		reason string
	}
	lacking := map[string]obstacle{}
	for _, t := range catalog {
		if t.Hardware != "" {
			continue
		}
		if t.Scope.Shared == (len(t.Scope.Targets) > 0) {
			return nil, fmt.Errorf("%s declares no scope: a target set, or shared", t.Name)
		}
		for _, target := range t.Scope.Targets {
			if _, hosted := availability.Hosts[target]; !hosted {
				return nil, fmt.Errorf("%s is for %s, which no role hosts", t.Name, target)
			}
		}
		if selection.planned[t.Name] == plan.StateHit {
			continue
		}
		if entry, paused := selection.paused[t.Role]; paused {
			lacking[t.Name] = obstacle{[]string{t.Name}, fmt.Sprintf("the store lacks %s and its role %s is suspended: %s", t.Name, t.Role, entry.Reason)}
			continue
		}
		for _, need := range t.Needs {
			if stopped, ok := lacking[need]; ok {
				lacking[t.Name] = obstacle{append([]string{t.Name}, stopped.path...), stopped.reason}
				break
			}
		}
		if _, stopped := lacking[t.Name]; !stopped && selection.home(t).Role == "" {
			lacking[t.Name] = obstacle{[]string{t.Name}, fmt.Sprintf("the store lacks %s and every hosted role is suspended", t.Name)}
		}
	}
	for _, t := range catalog {
		if t.Hardware != "" {
			continue
		}
		root := Root{Task: t.Name, State: Selected}
		if entry, suspended := selection.suspension(t); suspended {
			root.State, root.Reason = Suspended, entry.Statement()
		} else if stopped, ok := lacking[t.Name]; ok {
			root.State, root.Path, root.Reason = Blocked, stopped.path, stopped.reason
		}
		selection.roots[t.Name] = root
	}
	var read func(name string)
	read = func(name string) {
		if selection.needed[name] {
			return
		}
		selection.needed[name] = true
		// A stored product serves its readers whole: the run reads nothing
		// it was built from.
		if selection.planned[name] == plan.StateHit {
			return
		}
		for _, need := range tasks[name].Needs {
			read(need)
		}
	}
	for _, t := range catalog {
		if selection.roots[t.Name].State == Selected {
			read(t.Name)
		}
	}
	return selection, nil
}

// suspension is the entry that takes t out of the run: the suspension of
// its role, or of a target it is for. A task for several targets needs each.
func (s *Selection) suspension(t task.Task) (Suspension, bool) {
	if entry, paused := s.paused[t.Role]; paused {
		return entry, true
	}
	for _, target := range t.Scope.Targets {
		if entry, halted := s.halted[target]; halted {
			return entry, true
		}
	}
	return Suspension{}, false
}

// Coverage reports the selection: how much the run verifies, and each task
// it leaves outstanding with the reason, in catalog order.
func (s *Selection) Coverage() Coverage {
	coverage := Coverage{Suspensions: s.policy.Suspensions, Suspended: []Root{}, Blocked: []Root{}}
	if coverage.Suspensions == nil {
		coverage.Suspensions = []Suspension{}
	}
	for _, t := range s.catalog {
		root, hosted := s.roots[t.Name]
		switch {
		case !hosted:
		case root.State == Suspended:
			coverage.Suspended = append(coverage.Suspended, root)
		case root.State == Blocked:
			coverage.Blocked = append(coverage.Blocked, root)
		default:
			coverage.Selected++
		}
	}
	return coverage
}

// Divide names only work remaining after the full verified plan. Each
// job resolves the named tasks' dependencies again, without querying
// unrelated hits from the same group. A portable task belongs
// to the job of its first need that has an available role, and every other
// job awaits it; one that reads no such task runs in the Linux role's main
// job, whose runners cost least. Each miss the selection reads is assigned
// once, whichever selected tasks read it.
func (s *Selection) Divide() ([]Job, error) {
	return s.divide("", func(t task.Task) bool { return s.planned[t.Name] != plan.StateHit && s.needed[t.Name] })
}

// Sweep names every selected product the store holds that claims to follow
// its key, in the jobs that build its tree. Each job executes its tasks
// again from stored inputs and compares what it wrote. A push repeats only
// what it builds, so only a sweep rebuilds a product long after its inputs
// were fixed and finds an input its key does not name. A task with no
// stored product has nothing to compare, and a measurement follows no key.
func (s *Selection) Sweep() ([]Job, error) {
	return s.divide("reproduce-", func(t task.Task) bool {
		return s.planned[t.Name] == plan.StateHit && !t.Measures && s.roots[t.Name].State == Selected
	})
}

// divide gathers the hosted tasks include accepts into one job for each
// role and group, named prefix and then both.
func (s *Selection) divide(prefix string, include func(task.Task) bool) ([]Job, error) {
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
			return nil, fmt.Errorf("%s: no available hosted runner runs it", t.Name)
		}
		name := jobName(prefix, owner)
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

// jobName names the job that runs owner's role and group, after prefix.
func jobName(prefix string, owner task.Task) string {
	name := prefix + owner.Role
	// A release and its tests share one macOS toolchain. Keep them
	// on one runner so neither waits in a second capacity queue.
	if owner.Group != "" && !(owner.Role == role.MacOS && owner.Group == "tests") {
		name += "-" + owner.Group
	}
	return name
}

// shipped are the tasks the selected releases read, each with the release
// that reads it. A release the run does not select publishes nothing, so
// nothing of it is repeated. What ships follows its key all the way down: a
// release that reads a measurement or a task needing hardware fails.
func (s *Selection) shipped(releases []string) (map[string]string, error) {
	read := map[string]string{}
	var visit func(name, release string)
	visit = func(name, release string) {
		if read[name] != "" {
			return
		}
		read[name] = release
		for _, need := range s.tasks[name].Needs {
			visit(need, release)
		}
	}
	for _, release := range releases {
		if _, ok := s.tasks[release]; !ok {
			return nil, fmt.Errorf("the catalog declares no %s", release)
		}
		if s.roots[release].State == Selected {
			visit(release, release)
		}
	}
	for _, t := range s.catalog {
		release := read[t.Name]
		switch {
		case release == "":
		case t.Hardware != "":
			return nil, fmt.Errorf("%s reads %s, which needs %s", release, t.Name, t.Hardware)
		case t.Measures:
			return nil, fmt.Errorf("%s reads %s, which is a measurement", release, t.Name)
		}
	}
	return read, nil
}

// Reused names the stored products the selected releases read, in catalog
// order. Each owes a reproduction unless the store records one.
func (s *Selection) Reused(releases []string) ([]string, error) {
	read, err := s.shipped(releases)
	if err != nil {
		return nil, err
	}
	var reused []string
	for _, t := range s.catalog {
		if read[t.Name] != "" && s.planned[t.Name] == plan.StateHit {
			reused = append(reused, t.Name)
		}
	}
	return reused, nil
}

// Reproduce names what a run repeats before anything it releases is
// published: on each role, the tasks the selected releases read that the run
// builds, and those it reuses whose reproduction the store does not record.
// A reproduction job executes them again on another runner, in another
// directory, and requires every output to match the product the store
// holds. proven names the reused tasks whose record the store holds: the run
// that built such a product repeated it, and a run that stopped between
// publishing and repeating left none. A portable task repeats on the role
// that builds it.
func (s *Selection) Reproduce(releases []string, proven map[string]bool) ([]Job, error) {
	read, err := s.shipped(releases)
	if err != nil {
		return nil, err
	}
	var jobs []Job
	for _, t := range s.catalog {
		if read[t.Name] == "" {
			continue
		}
		if s.planned[t.Name] == plan.StateHit && proven[t.Name] {
			continue
		}
		owner := s.home(t).Role
		runner, ok := Runners[owner]
		if !ok {
			return nil, fmt.Errorf("%s: no available hosted runner runs it", t.Name)
		}
		at := slices.IndexFunc(jobs, func(job Job) bool { return job.Role == owner })
		if at < 0 {
			at, jobs = len(jobs), append(jobs, Job{Name: ReproduceJob(owner), Role: owner, Runner: runner})
		}
		jobs[at].Tasks = strings.TrimSpace(jobs[at].Tasks + " " + t.Name)
	}
	return jobs, nil
}

// ReproduceJob names the job that repeats what a role's releases read.
func ReproduceJob(host string) string { return "reproduce-" + host }

// Awaited names the jobs of a push whose end may still supply what a release
// lacks: the job that runs a required task without a product, and the job
// that repeats its role's inputs for an input without a reproduction. A
// release waits for exactly these, so a job that holds nothing it requires
// delays it by nothing. stored gives the evidence the store holds for a task.
func (s *Selection) Awaited(release Release, stored func(task string) (Evidence, bool)) []string {
	if release.Held != "" {
		return nil
	}
	var names []string
	await := func(name string) {
		if name != "" && !slices.Contains(names, name) {
			names = append(names, name)
		}
	}
	for _, name := range release.Checks {
		evidence, found := stored(name)
		produced := found && evidence.Key != "" && evidence.Product != ""
		if !produced {
			await(s.Job(name))
		}
		if host := s.Host(name); host != "" && slices.Contains(release.Inputs, name) && !(produced && evidence.Reproduction != "") {
			await(ReproduceJob(host))
		}
	}
	return names
}

// Due names what a role repeats once its own jobs have ended: each input
// of a release the run may publish that the role runs, whose reproduction
// the store does not record. A release is due on a role only when every
// task it requires that the role runs has its product, so a job of the role
// that failed leaves the release unrepeated there, and what another role
// runs holds nothing back. waiting says, for each release that is not due,
// the first such task without a product.
func (s *Selection) Due(releases []Release, host string, proven map[string]bool) (tasks, waiting []string) {
	due := map[string]bool{}
	for _, release := range releases {
		if release.Held != "" {
			continue
		}
		lacking := slices.IndexFunc(release.Checks, func(name string) bool {
			return s.Host(name) == host && s.planned[name] != plan.StateHit
		})
		if lacking >= 0 {
			waiting = append(waiting, fmt.Sprintf("%s: %s has no product under the key this revision derives", release.Name, release.Checks[lacking]))
			continue
		}
		for _, name := range release.Inputs {
			if s.Host(name) == host && !proven[name] {
				due[name] = true
			}
		}
	}
	for _, t := range s.catalog {
		if due[t.Name] {
			tasks = append(tasks, t.Name)
		}
	}
	return tasks, waiting
}

// Host is the role that runs a task under the availability policy: its own,
// or for a portable task the role of the job that builds it. No role runs a
// task whose role is suspended.
func (s *Selection) Host(name string) string { return s.home(s.tasks[name]).Role }

// Job names the job of a push that runs a task, as Divide names it.
func (s *Selection) Job(name string) string {
	owner := s.home(s.tasks[name])
	if owner.Role == "" {
		return ""
	}
	return jobName("", owner)
}

// home is the task whose role and group t runs with: t itself, or for a
// portable task its first need that resolves to an available role. A
// portable task that reads no such task runs on the Linux role, or on the
// first role still available. It has no role when every role is suspended,
// or when t's own is.
func (s *Selection) home(t task.Task) task.Task {
	if t.Role != "" {
		if _, paused := s.paused[t.Role]; paused {
			return task.Task{}
		}
		return t
	}
	for _, need := range t.Needs {
		if found := s.resolved(s.tasks[need]); found.Role != "" {
			return found
		}
	}
	candidates := append([]string{role.Linux}, Roles()...)
	for _, candidate := range candidates {
		if _, paused := s.paused[candidate]; !paused {
			return task.Task{Role: candidate}
		}
	}
	return task.Task{}
}

// resolved is the available task t's role resolves through, or none.
func (s *Selection) resolved(t task.Task) task.Task {
	if t.Role != "" {
		if _, paused := s.paused[t.Role]; paused {
			return task.Task{}
		}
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

// Available are the roles the run uses, in name order. Each runs the checks
// that belong to a role and to no task: Collider's own tests and its setup
// report there, and the published SDK's consumer.
func (s *Selection) Available() []Host {
	hosts := []Host{}
	for _, name := range Roles() {
		if _, paused := s.paused[name]; !paused {
			hosts = append(hosts, Host{Role: name, Runner: Runners[name]})
		}
	}
	return hosts
}

// A Probe is a suspended role and the suspension that holds it. A run looks
// at such a role's runner without depending on it, so the condition for
// resuming is observed where it would be met.
type Probe struct {
	Host
	Owner  string `json:"owner"`
	Reason string `json:"reason"`
	Resume string `json:"resume"`
}

// Probes are the suspended roles, in name order.
func (s *Selection) Probes() []Probe {
	probes := []Probe{}
	for _, name := range Roles() {
		if entry, paused := s.paused[name]; paused {
			probes = append(probes, Probe{Host: Host{Role: name, Runner: Runners[name]}, Owner: entry.Owner, Reason: entry.Reason, Resume: entry.Resume})
		}
	}
	return probes
}

// The jobs of the verification workflow that check a revision and no task.
// The plan validates the whole graph and needs only a runner. Hygiene checks
// the tree with the Linux role's tools, and each role's own job tests
// Collider there.
const (
	PlanGate    = "plan"
	HygieneGate = "hygiene"
)

// RoleGate names the job that tests Collider on a role's runner.
func RoleGate(name string) string { return "collider (" + Runners[name] + ")" }

// A Release is something the catalog publishes outside the product store:
// the closed list of what it requires, and whether this run may publish it.
// The lists follow from the targets the release is for, so a platform's own
// package requires nothing of another platform.
type Release struct {
	Name string `json:"name"`
	// Targets are the targets it is for.
	Targets []string `json:"targets,omitempty"`
	// Gates are the jobs it requires of the run: the plan, hygiene and
	// Collider's tests on the Linux role, where the run is planned, and
	// Collider's tests on each role that hosts one of its targets.
	Gates []string `json:"gates,omitempty"`
	// Checks are the hosted tasks it requires, in catalog order: every task
	// for its targets and no other, every shared task, and everything it
	// reads.
	Checks []string `json:"checks,omitempty"`
	// Inputs are the release and the tasks it reads, each of which is
	// executed twice alike before the release is published.
	Inputs []string `json:"inputs,omitempty"`
	// Held says why the run publishes none of it.
	Held string `json:"held,omitempty"`
}

// Releases decides each release. A release is held when the run does not
// select it, when a role one of its gates runs on is suspended, and while a
// check it requires is outstanding. A task for its targets is outstanding
// when the run leaves it out, however warm the store is: the policy says
// the run does not verify that target. A shared task, or an
// input for another target, is outstanding only when the store lacks its
// product and the run does not produce it: a product protected main
// published under the key this revision derives was verified for exactly
// these inputs, whichever role has since been suspended.
func (s *Selection) Releases(releases []string) ([]Release, error) {
	decided := make([]Release, 0, len(releases))
	for _, name := range releases {
		release, ok := s.tasks[name]
		if !ok {
			return nil, fmt.Errorf("the catalog declares no %s", name)
		}
		if len(release.Scope.Targets) == 0 {
			return nil, fmt.Errorf("%s is released for no target", name)
		}
		decision := Release{Name: name, Targets: release.Scope.Targets}
		reads := map[string]bool{}
		var read func(string)
		read = func(task string) {
			if reads[task] {
				return
			}
			reads[task] = true
			for _, need := range s.tasks[task].Needs {
				read(need)
			}
		}
		read(name)
		roles := []string{role.Linux}
		for _, target := range release.Scope.Targets {
			if host := s.hosts[target]; !slices.Contains(roles, host) {
				roles = append(roles, host)
			}
		}
		decision.Gates = []string{PlanGate, HygieneGate}
		for _, host := range roles {
			decision.Gates = append(decision.Gates, RoleGate(host))
			if entry, paused := s.paused[host]; paused && decision.Held == "" {
				decision.Held = fmt.Sprintf("its gates need the role %s: %s", host, entry.Statement())
			}
		}
		outstanding, first := 0, Root{}
		for _, t := range s.catalog {
			root, hosted := s.roots[t.Name]
			if !hosted {
				continue
			}
			// A task for several targets needs each of them, so it is a
			// check of a release for all of them and of no narrower one.
			own := len(t.Scope.Targets) > 0 && !slices.ContainsFunc(t.Scope.Targets, func(target string) bool {
				return !slices.Contains(release.Scope.Targets, target)
			})
			if !own && !t.Scope.Shared && !reads[t.Name] {
				continue
			}
			decision.Checks = append(decision.Checks, t.Name)
			if reads[t.Name] {
				decision.Inputs = append(decision.Inputs, t.Name)
			}
			if root.State == Selected || !own && (s.planned[t.Name] == plan.StateHit || s.needed[t.Name]) {
				continue
			}
			if outstanding == 0 {
				first = root
			}
			outstanding++
		}
		switch root := s.roots[name]; {
		case root.State != Selected:
			decision.Held = root.Reason
		case decision.Held == "" && outstanding > 0:
			decision.Held = fmt.Sprintf("%d of its checks are outstanding, such as %s: %s", outstanding, first.Task, first.Reason)
		}
		decided = append(decided, decision)
	}
	return decided, nil
}

// A Fetch is an available role and the releases a sweep retrieves on it.
type Fetch struct {
	Host
	// Releases names them, separated by spaces as a job's tasks are.
	Releases string `json:"releases"`
}

// Fetches are the releases each available role retrieves as a consumer of
// the store does: every release the run does not hold that is for a target
// the role hosts. A platform's package is a candidate on its own role while
// the release for every platform is held, and a role with no candidate is
// left out.
func (s *Selection) Fetches(releases []Release) []Fetch {
	fetches := []Fetch{}
	for _, host := range s.Available() {
		var names []string
		for _, release := range releases {
			if release.Held == "" && slices.ContainsFunc(release.Targets, func(target string) bool { return s.hosts[target] == host.Role }) {
				names = append(names, release.Name)
			}
		}
		if len(names) > 0 {
			fetches = append(fetches, Fetch{Host: host, Releases: strings.Join(names, " ")})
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
