// Package plan resolves, builds, and publishes a selection of tasks.
//
// A consumer's key reads the verified output digests of its producers, so the
// planner resolves products in dependency order and downloads a payload only
// when a key, an action, or a requested output reads its bytes.
package plan

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	digest "github.com/opencontainers/go-digest"
	"oras.land/oras-go/v2/registry/remote"

	"github.com/nucleus-os/nucleus/collider/internal/execution"
	"github.com/nucleus-os/nucleus/collider/internal/graph"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Options configure one resolution.
type Options struct {
	Workspace  string
	Repository *remote.Repository
	Verifier   *product.Verifier
	// FetchOnly forbids execution: every selected task must be a verified hit.
	FetchOnly bool
	// Publish pushes every executed result and proves it with Signer.
	Publish bool
	Signer  *product.Signer
	// Reproduce re-executes every selected task this host owns, hits
	// included, and requires each output to match the stored product's.
	Reproduce bool
	// DryRun resolves without executing: a miss reports that it would
	// execute, and its dependents that they wait on it.
	DryRun bool
	// Run shares this job's executed results, and its failures, with the
	// other jobs of a run that cannot publish, and answers their misses with
	// what those jobs share. It is the run's artifacts.
	Run RunStore
	// Await, when positive, divides the work between hosted jobs that run at
	// once: this run executes only the tasks its patterns name for its own
	// role, and waits up to Await for every other task's product to appear
	// in the repository, published by the job that names it.
	Await time.Duration
	// Attempt names the hosted run attempt, RUN-ATTEMPT, whose jobs divide
	// the work. A job that cannot produce a task it names records the
	// failure for the attempt, and a job awaiting that product stops.
	Attempt string
	// Expect holds each task's key as another host derived it, which this
	// host must derive too: every role computes every key alike.
	Expect map[string]string
	// Test narrows the selected test tasks.
	Test task.TestSelection
	Log  io.Writer
}

// Result records how one task was satisfied.
type Result struct {
	Task    string   `json:"task"`
	Role    string   `json:"role"`
	Key     string   `json:"key"`
	State   string   `json:"state"`
	Miss    string   `json:"miss,omitempty"`
	Blocked []string `json:"blocked,omitempty"`
	// Error says why a failed task failed.
	Error   string            `json:"error,omitempty"`
	Outputs map[string]string `json:"outputs"`
	Subject string            `json:"subject,omitempty"`
	// Local marks a result keyed by this host's own toolchains, which differ
	// from the declared ones; Differences lists how. A local result is never
	// published.
	Local       bool     `json:"local,omitempty"`
	Differences []string `json:"differences,omitempty"`
	// Awaited marks a task another job produces for this run.
	Awaited bool `json:"awaited,omitempty"`
	// Inputs are the canonical inputs the key hashes.
	Inputs json.RawMessage `json:"inputs,omitempty"`
	Timing Timing          `json:"timing"`
}

// Timing separates lookup, execution, publication, and fetch costs.
type Timing struct {
	LookupSeconds  float64 `json:"lookupSeconds"`
	ExecuteSeconds float64 `json:"executeSeconds,omitempty"`
	PublishSeconds float64 `json:"publishSeconds,omitempty"`
	FetchSeconds   float64 `json:"fetchSeconds,omitempty"`
	FetchedBytes   int64   `json:"fetchedBytes,omitempty"`
}

const (
	StateHit        = "hit"
	StateCached     = "cached"
	StateHanded     = "handed off"
	StatePending    = "would execute"
	StateWaiting    = "waiting"
	StateExecuted   = "executed"
	StateReproduced = "reproduced"
	StateFailed     = "failed"
	StateBlocked    = "blocked"
)

type planner struct {
	Options
	env    *task.Env
	host   string
	work   string
	tasks  map[string]task.Task
	order  []string
	named  map[string]bool
	report *execution.Report
	// handoff holds what the run's other jobs shared, with Run.
	handoff *product.Handoff

	// mu guards the maps below and the session; tasks resolve concurrently.
	mu      sync.Mutex
	results map[string]*Result
	remote  map[string]product.VerifiedProduct
	cached  map[string]product.LocalResult
	handed  map[string]product.HandedResult
	local   map[string]map[string]string
	// fetching serializes the fetches of one task's outputs.
	fetching map[string]*sync.Mutex
	session  *execution.Session
	// poll is how often an awaited product is looked up again.
	poll time.Duration
	// lookup finds a key's verified product, and observe reads this host's
	// tool facts.
	lookup  func(ctx context.Context, key string) (product.VerifiedProduct, error)
	observe func(ctx context.Context, t task.Task, declared map[string]string) (map[string]string, []string, error)
}

// Session holds the local outputs of one resolution until Close.
type Session struct{ planner *planner }

// Fetch returns a local copy of a task output, downloading a verified hit.
func (session Session) Fetch(ctx context.Context, task, slot string) (string, error) {
	return session.planner.fetch(ctx, task, slot)
}

// RunStore keeps files under names for the jobs of one run.
type RunStore interface {
	Put(ctx context.Context, name, path string) error
	Get(ctx context.Context, name, destination string) (bool, error)
}

// Close removes the session's local outputs.
func (session Session) Close() error {
	return os.RemoveAll(session.planner.work)
}

// Results reports every selected task in dependency order, including fetch
// costs incurred after Run returned.
func (session Session) Results() []Result {
	p := session.planner
	p.mu.Lock()
	defer p.mu.Unlock()
	results := make([]Result, 0, len(p.order))
	for _, name := range p.order {
		results = append(results, *p.results[name])
	}
	return results
}

// Run satisfies the tasks of catalog whose names match a pattern, with their
// dependencies. Patterns use path.Match syntax over task names. The caller
// reads the results from, and closes, the returned session.
func Run(ctx context.Context, options Options, catalog []task.Task, patterns []string) (*Session, error) {
	host, err := role.Host()
	if err != nil {
		return nil, err
	}
	baseline, err := role.Load(options.Workspace)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(filepath.Join(options.Workspace, ".nucleus"), 0700); err != nil {
		return nil, err
	}
	work, err := os.MkdirTemp(filepath.Join(options.Workspace, ".nucleus"), "plan-*")
	if err != nil {
		return nil, err
	}
	p := newPlanner(options, host, baseline, work)
	session := &Session{planner: p}
	for _, t := range catalog {
		if _, exists := p.tasks[t.Name]; exists {
			return session, fmt.Errorf("the catalog declares %s twice", t.Name)
		}
		p.tasks[t.Name] = t
	}
	selected := make(map[string]bool)
	var visit func(string) error
	visit = func(name string) error {
		t, ok := p.tasks[name]
		if !ok {
			return fmt.Errorf("unknown task %q", name)
		}
		if selected[name] {
			return nil
		}
		selected[name] = true
		for _, need := range t.Needs {
			if err := visit(need); err != nil {
				return fmt.Errorf("%s: %w", name, err)
			}
		}
		return nil
	}
	for _, pattern := range patterns {
		matched := false
		for _, t := range catalog {
			ok, err := path.Match(pattern, t.Name)
			if err != nil {
				return session, fmt.Errorf("task pattern %q: %w", pattern, err)
			}
			if ok {
				matched = true
				p.named[t.Name] = true
				if err := visit(t.Name); err != nil {
					return session, err
				}
			}
		}
		if !matched {
			return session, fmt.Errorf("no task matches %q", pattern)
		}
	}
	err = p.resolveAll(ctx, catalog, selected)
	if p.session != nil {
		err = errors.Join(err, p.session.Close())
		fmt.Fprintln(p.Log, "Run:", p.session.Dir())
	}
	if path := os.Getenv("GITHUB_STEP_SUMMARY"); path != "" && !p.DryRun {
		err = errors.Join(err, p.appendSummary(path, catalog, selected))
	}
	return session, err
}

// appendSummary adds the run's tasks to the job summary: each task's state,
// key, and time, then the end of every failure's output.
func (p *planner) appendSummary(path string, catalog []task.Task, selected map[string]bool) error {
	var text strings.Builder
	text.WriteString("### Collider\n\n| Task | State | Key | Time |\n| --- | --- | --- | --- |\n")
	var failed []*Result
	for _, t := range catalog {
		result := p.results[t.Name]
		if !selected[t.Name] || result == nil {
			continue
		}
		state, key, elapsed := result.State, "", ""
		if result.Awaited && (state == StateHit || state == StateCached) {
			state = "awaited"
		}
		if len(result.Blocked) > 0 {
			state += " by " + strings.Join(result.Blocked, ", ")
		}
		if len(result.Key) >= 12 {
			key = "`" + result.Key[:12] + "`"
		}
		timing := result.Timing
		if seconds := timing.LookupSeconds + timing.ExecuteSeconds + timing.PublishSeconds + timing.FetchSeconds; seconds >= 0.05 {
			elapsed = (time.Duration(seconds * float64(time.Second))).Round(100 * time.Millisecond).String()
		}
		fmt.Fprintf(&text, "| `%s` | %s | %s | %s |\n", t.Name, state, key, elapsed)
		if result.State == StateFailed {
			failed = append(failed, result)
		}
	}
	for _, result := range failed {
		action, lines := p.report.Failure(result.Task)
		fmt.Fprintf(&text, "\n<details><summary><code>%s</code> failed</summary>\n\n", result.Task)
		if result.Error != "" {
			fmt.Fprintf(&text, "%s\n\n", html.EscapeString(result.Error))
		}
		if len(lines) > 0 {
			fmt.Fprintf(&text, "The end of `%s`:\n\n~~~~\n", action)
			for _, line := range lines {
				text.WriteString(strings.ReplaceAll(line, "~~~~", "~ ~ ~ ~") + "\n")
			}
			text.WriteString("~~~~\n")
		}
		text.WriteString("\n</details>\n")
	}
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0644)
	if err != nil {
		return err
	}
	_, err = file.WriteString(text.String())
	return errors.Join(err, file.Close())
}

// newPlanner prepares a resolution on host, which looks keys up in the
// options' repository and observes this machine's tools.
func newPlanner(options Options, host string, baseline role.Baseline, work string) *planner {
	if options.Log == nil {
		options.Log = io.Discard
	}
	report := execution.NewReport(options.Log, os.Getenv("GITHUB_ACTIONS") == "true")
	report.Workspace = options.Workspace
	options.Log = report.Notes()
	p := &planner{
		Options: options, host: host, work: work, report: report,
		tasks:    make(map[string]task.Task),
		named:    make(map[string]bool),
		results:  make(map[string]*Result),
		remote:   make(map[string]product.VerifiedProduct),
		cached:   make(map[string]product.LocalResult),
		handed:   make(map[string]product.HandedResult),
		local:    make(map[string]map[string]string),
		fetching: make(map[string]*sync.Mutex),
		poll:     20 * time.Second,
	}
	if options.Run != nil {
		p.handoff = product.NewHandoff(filepath.Join(work, "handoff"))
	}
	p.lookup = func(ctx context.Context, key string) (product.VerifiedProduct, error) {
		return options.Verifier.Lookup(ctx, options.Repository, key)
	}
	p.observe = func(ctx context.Context, t task.Task, declared map[string]string) (map[string]string, []string, error) {
		return observe(ctx, baseline, t, declared)
	}
	p.env = &task.Env{
		Workspace: options.Workspace, Baseline: baseline, Log: options.Log,
		Digest: p.digest, Fetch: p.fetch, Execute: p.execute, Test: options.Test,
	}
	return p
}

// resolveAll resolves the selected tasks, each as soon as its needs have
// resolved. The catalog lists producers before consumers, which is the order
// the results are reported in. A failure blocks its dependents; independent
// tasks still resolve, so one run reports every failure.
func (p *planner) resolveAll(ctx context.Context, catalog []task.Task, selected map[string]bool) error {
	done := make(map[string]chan struct{})
	var order []task.Task
	for _, t := range catalog {
		if !selected[t.Name] {
			continue
		}
		for _, need := range t.Needs {
			if done[need] == nil {
				return fmt.Errorf("%s needs %s, which the catalog lists after it", t.Name, need)
			}
		}
		done[t.Name] = make(chan struct{})
		p.order = append(p.order, t.Name)
		order = append(order, t)
	}
	var failures []error
	var failuresMu sync.Mutex
	var wait sync.WaitGroup
	for _, t := range order {
		wait.Go(func() {
			defer close(done[t.Name])
			for _, need := range t.Needs {
				<-done[need]
			}
			if err := p.resolveReady(ctx, t); err != nil {
				failuresMu.Lock()
				failures = append(failures, fmt.Errorf("%s: %w", t.Name, err))
				failuresMu.Unlock()
			}
		})
	}
	wait.Wait()
	slices.SortFunc(failures, func(a, b error) int { return strings.Compare(a.Error(), b.Error()) })
	return errors.Join(failures...)
}

// resolveReady resolves a task whose needs have all resolved.
func (p *planner) resolveReady(ctx context.Context, t task.Task) error {
	var blocked, waiting []string
	p.mu.Lock()
	for _, need := range t.Needs {
		switch p.results[need].State {
		case StateFailed, StateBlocked:
			blocked = append(blocked, need)
		case StatePending, StateWaiting:
			waiting = append(waiting, need)
		}
	}
	switch {
	case len(blocked) > 0:
		p.results[t.Name] = &Result{Task: t.Name, Role: t.Role, State: StateBlocked, Blocked: blocked}
	case len(waiting) > 0:
		// Its key reads outputs no run has produced yet.
		p.results[t.Name] = &Result{Task: t.Name, Role: t.Role, State: StateWaiting, Blocked: waiting}
	}
	_, settled := p.results[t.Name]
	p.mu.Unlock()
	if settled {
		return nil
	}
	result, err := p.resolve(ctx, t)
	p.mu.Lock()
	defer p.mu.Unlock()
	if result == nil {
		result = &Result{Task: t.Name, Role: t.Role}
		p.results[t.Name] = result
	}
	if err != nil {
		result.State, result.Error = StateFailed, err.Error()
		if result.Key != "" && !result.Local && !p.awaited(t) {
			var markErr error
			switch {
			case p.Run != nil:
				reason := filepath.Join(p.work, t.Name+".failure")
				if markErr = os.WriteFile(reason, []byte(t.Name+": "+err.Error()), 0644); markErr == nil {
					markErr = p.Run.Put(ctx, p.failureName(result.Key), reason)
				}
			case p.Publish && p.Attempt != "":
				markErr = product.MarkFailed(ctx, p.Repository, p.Attempt, result.Key, t.Name+": "+err.Error())
			}
			if markErr != nil {
				err = errors.Join(err, fmt.Errorf("record the failure for awaiting jobs: %w", markErr))
			}
		}
	}
	return err
}

// awaited reports whether another job produces a task this run needs: one
// it does not name, or names for another role.
func (p *planner) awaited(t task.Task) bool {
	return p.Await > 0 && (!p.named[t.Name] || !p.runsHere(t.Role))
}

// runsHere reports whether this host executes a miss of a task of role: its
// own role's, or a portable task's, which needs no role's tools.
func (p *planner) runsHere(role string) bool { return role == "" || role == p.host }

// await looks a key up until its product appears, for at most Await.
func (p *planner) await(ctx context.Context, t task.Task, key string) (product.VerifiedProduct, error) {
	deadline := time.Now().Add(p.Await)
	fmt.Fprintf(p.Log, "%-30s %s  awaiting its product\n", t.Name, key[:12])
	for {
		verified, err := p.lookup(ctx, key)
		if err == nil || !(errors.Is(err, product.ErrMissing) || errors.Is(err, product.ErrUnproven)) {
			return verified, err
		}
		if p.Run != nil {
			found, reason, sharedErr := p.shared(ctx, key)
			if found {
				// The handoff now holds it: resolve reports it handed.
				return verified, product.ErrMissing
			}
			if errors.Is(sharedErr, errSharedFailure) {
				return verified, fmt.Errorf("the job producing it failed: %s", reason)
			}
			if sharedErr != nil {
				return verified, sharedErr
			}
		} else if p.Attempt != "" {
			reason, failed, failedErr := product.Failed(ctx, p.Repository, p.Attempt, key)
			if failedErr != nil {
				return verified, failedErr
			}
			if failed {
				return verified, fmt.Errorf("the job producing it failed: %s", reason)
			}
		}
		if !time.Now().Add(p.poll).Before(deadline) {
			return verified, fmt.Errorf("no job published product %s within %s (%v)", key, p.Await, err)
		}
		select {
		case <-time.After(p.poll):
		case <-ctx.Done():
			return verified, ctx.Err()
		}
	}
}

// inputs completes a task's own inputs with its recipe identity and the
// declarations of every tool it reads.
func (p *planner) inputs(ctx context.Context, t task.Task) (identity.Inputs, error) {
	var inputs identity.Inputs
	if t.Inputs != nil {
		var err error
		if inputs, err = t.Inputs(ctx, p.env); err != nil {
			return inputs, err
		}
	}
	recipe, err := identity.RecipeSources(ctx, p.Workspace, t.Recipe)
	if err != nil {
		return inputs, err
	}
	baseline := p.env.Baseline
	tools := map[string]string{"go": baseline.Go}
	switch t.Role {
	case role.Linux:
		tools["system"] = baseline.Linux.System
	case role.MacOS:
		tools["system"] = baseline.MacOS.System
	case "":
		// A portable task is Go over its inputs: it reads no system.
		if len(t.Tools) > 0 {
			return inputs, fmt.Errorf("a task without a role reads no tools, but declares %v", t.Tools)
		}
	default:
		return inputs, fmt.Errorf("unsupported role %q", t.Role)
	}
	for _, name := range t.Tools {
		switch {
		case name == "swift":
			tools[name], err = baseline.Swift(t.Role)
		case name == "xcode" && t.Role == role.MacOS:
			tools[name] = baseline.MacOS.Xcode
		case name == role.AndroidNDKTool && t.Role == role.Linux:
			tools[name] = baseline.Linux.AndroidNDK
			if tools[name] == "" {
				err = fmt.Errorf("the linux-x86_64 baseline declares no Android NDK")
			}
		case t.Role == role.Linux:
			tools[name], err = baseline.Package(name)
		default:
			err = fmt.Errorf("%s does not declare tool %s", t.Role, name)
		}
		if err != nil {
			return inputs, err
		}
	}
	for name, value := range inputs.Tools {
		if _, declared := tools[name]; declared {
			return inputs, fmt.Errorf("tool %s is declared twice", name)
		}
		tools[name] = value
	}
	inputs.Task, inputs.Role, inputs.Outputs, inputs.Tools = t.Name, t.Role, slices.Sorted(slices.Values(t.Outputs)), tools
	inputs.Sources = append(inputs.Sources, recipe...)
	return inputs, nil
}

func (p *planner) execute(ctx context.Context, actions []task.Action) error {
	converted := make([]execution.Action, 0, len(actions))
	for _, action := range actions {
		converted = append(converted, execution.Action{
			Task:    graph.Task{Name: action.Name, Dependencies: action.After, Exclusive: action.Exclusive},
			Command: action.Command,
			Func:    action.Func,
		})
	}
	// The first execution admits this command to the checkout; resolving
	// alone never takes it.
	p.mu.Lock()
	if p.session == nil {
		session, err := execution.Open(ctx, p.Workspace, p.report)
		if err != nil {
			p.mu.Unlock()
			return err
		}
		p.session = session
	}
	session := p.session
	p.mu.Unlock()
	return session.Run(ctx, converted)
}

func (p *planner) resolve(ctx context.Context, t task.Task) (*Result, error) {
	inputs, err := p.inputs(ctx, t)
	if err != nil {
		return nil, fmt.Errorf("derive inputs: %w", err)
	}
	key, encoded, err := inputs.Key()
	if err != nil {
		return nil, err
	}
	result := &Result{Task: t.Name, Role: t.Role, Key: key, Outputs: make(map[string]string), Inputs: encoded, Awaited: p.awaited(t)}
	p.mu.Lock()
	p.results[t.Name] = result
	p.mu.Unlock()
	if want, ok := p.Expect[t.Name]; ok && want != key {
		return result, fmt.Errorf("this %s host derives key %s, where the run's planning job derived %s: "+
			"the roles disagree on the task's inputs; compare collider plan --json on both", p.host, key, want)
	}

	started := time.Now()
	verified, err := p.lookup(ctx, key)
	if p.awaited(t) && !p.DryRun && (errors.Is(err, product.ErrMissing) || errors.Is(err, product.ErrUnproven)) {
		if _, handed := p.handoffResult(key); !handed {
			verified, err = p.await(ctx, t, key)
		}
	}
	result.Timing.LookupSeconds = time.Since(started).Seconds()
	var expected map[string]string
	switch {
	case err == nil:
		for slot, output := range verified.Outputs {
			result.Outputs[slot] = output.Digest.String()
		}
		if !p.Reproduce || !p.runsHere(t.Role) {
			result.State = StateHit
			p.mu.Lock()
			p.remote[t.Name] = verified
			p.mu.Unlock()
			p.log(result)
			return result, nil
		}
		expected, result.Outputs = result.Outputs, make(map[string]string)
	case errors.Is(err, product.ErrMissing):
		result.Miss = "missing"
	case errors.Is(err, product.ErrUnproven):
		result.Miss = "unproven"
	default:
		return result, fmt.Errorf("look up %s: %w", key, err)
	}
	if expected == nil {
		result.State = "missing"
	}
	// An earlier job of this contributor run produced it.
	if handed, ok := p.handoffResult(key); ok && expected == nil {
		for slot, descriptor := range handed.Outputs {
			result.Outputs[slot] = descriptor.Digest.String()
		}
		result.State = StateHanded
		p.mu.Lock()
		p.handed[t.Name] = handed
		p.mu.Unlock()
		p.log(result)
		return result, nil
	}
	if p.Reproduce && expected == nil {
		return result, fmt.Errorf("product %s is %s; reproduction compares against stored products", key, result.Miss)
	}
	if p.FetchOnly {
		return result, fmt.Errorf("product %s is %s; this run is fetch-only", key, result.Miss)
	}
	if !p.runsHere(t.Role) || p.awaited(t) {
		if p.DryRun {
			result.State = StatePending
			result.Miss += " here; " + t.Role + " produces it"
			p.log(result)
			return result, nil
		}
		if t.Role == p.host {
			return result, fmt.Errorf("product %s is %s; another job produces it", key, result.Miss)
		}
		return result, fmt.Errorf("product %s is %s; its producer runs on %s", key, result.Miss, t.Role)
	}
	observed, differences, err := p.observe(ctx, t, inputs.Tools)
	if err != nil {
		return result, err
	}
	if len(differences) > 0 {
		if p.Publish || expected != nil {
			return result, fmt.Errorf("this host differs from collider/roles.json, so its results cannot be published or compared:\n  %s", strings.Join(differences, "\n  "))
		}
		// The host's own toolchains key its result, so it can never stand
		// for the declared one.
		inputs.Tools = observed
		if key, encoded, err = inputs.Key(); err != nil {
			return result, err
		}
		result.Key, result.Local, result.Differences, result.Inputs = key, true, differences, encoded
	}
	if !p.Publish && expected == nil {
		saved, found, err := product.LoadLocal(ctx, key)
		if err != nil {
			return result, err
		}
		if found {
			for slot, descriptor := range saved {
				result.Outputs[slot] = descriptor.Digest.String()
			}
			result.State = StateCached
			p.mu.Lock()
			p.cached[t.Name] = saved
			p.mu.Unlock()
			p.log(result)
			return result, nil
		}
	}
	if p.DryRun {
		result.State = StatePending
		p.log(result)
		return result, nil
	}
	directory := filepath.Join(p.work, t.Name)
	if err := os.MkdirAll(directory, 0700); err != nil {
		return result, err
	}
	reason := result.Miss
	if expected != nil {
		reason = "reproducing"
	}
	fmt.Fprintf(p.Log, "%-30s %s  executing (%s)\n", t.Name, key[:12], reason)
	started = time.Now()
	outputs, err := t.Run(ctx, p.env, directory)
	result.Timing.ExecuteSeconds = time.Since(started).Seconds()
	if err != nil {
		return result, err
	}
	declared := slices.Sorted(func(yield func(string) bool) {
		for slot := range outputs {
			if !yield(slot) {
				return
			}
		}
	})
	if !slices.Equal(declared, inputs.Outputs) {
		return result, fmt.Errorf("produced outputs %v, declared %v", declared, inputs.Outputs)
	}
	published := make(map[string]product.Output, len(outputs))
	for slot, path := range outputs {
		sum, err := fileDigest(path)
		if err != nil {
			return result, err
		}
		result.Outputs[slot] = sum.String()
		published[slot] = product.Output{Path: path, MediaType: "application/octet-stream"}
	}
	p.mu.Lock()
	p.local[t.Name] = outputs
	p.mu.Unlock()
	if expected != nil {
		var differing []string
		for slot, digest := range expected {
			if result.Outputs[slot] != digest {
				differing = append(differing, fmt.Sprintf("%s: stored %s, rebuilt %s", slot, digest, result.Outputs[slot]))
			}
		}
		if len(differing) > 0 {
			slices.Sort(differing)
			return result, fmt.Errorf("rebuilt outputs differ from the stored product:\n  %s", strings.Join(differing, "\n  "))
		}
		result.State = StateReproduced
		p.log(result)
		return result, nil
	}
	result.State = StateExecuted
	if _, err := product.SaveLocal(ctx, key, outputs); err != nil {
		return result, fmt.Errorf("keep the result: %w", err)
	}
	if p.Publish {
		started = time.Now()
		descriptor, err := product.Publish(ctx, p.Repository, key, published)
		result.Timing.PublishSeconds = time.Since(started).Seconds()
		if err != nil {
			return result, fmt.Errorf("publish: %w", err)
		}
		reference := p.Repository.Reference
		name := reference.Registry + "/" + reference.Repository + ":sha256-" + key
		if err := p.Signer.Prove(ctx, p.Repository, name, descriptor.Digest); err != nil {
			return result, err
		}
		result.Timing.PublishSeconds = time.Since(started).Seconds()
		result.Subject = descriptor.Digest.String()
	}
	if p.Run != nil && !result.Local {
		started = time.Now()
		if err := p.share(ctx, t, key, outputs); err != nil {
			return result, fmt.Errorf("share with the run: %w", err)
		}
		result.Timing.PublishSeconds = time.Since(started).Seconds()
	}
	p.log(result)
	return result, nil
}

func (p *planner) log(result *Result) {
	detail := result.State
	if result.Local {
		detail += " under this host's toolchains"
	}
	if result.Miss != "" {
		detail += " after " + result.Miss + " lookup"
	}
	if result.Subject != "" {
		detail += ", published " + result.Subject
	}
	fmt.Fprintf(p.Log, "%-30s %s  %s\n", result.Task, result.Key[:12], detail)
}

// digest returns a producer's verified or produced output digest.
func (p *planner) digest(task, slot string) (string, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	result, ok := p.results[task]
	if !ok {
		return "", fmt.Errorf("%s is not resolved", task)
	}
	sum, ok := result.Outputs[slot]
	if !ok {
		return "", fmt.Errorf("%s has no output %q", task, slot)
	}
	return sum, nil
}

func (p *planner) fetch(ctx context.Context, task, slot string) (string, error) {
	p.mu.Lock()
	lock := p.fetching[task]
	if lock == nil {
		lock = new(sync.Mutex)
		p.fetching[task] = lock
	}
	p.mu.Unlock()
	lock.Lock()
	defer lock.Unlock()

	p.mu.Lock()
	path, staged := p.local[task][slot]
	saved, isCached := p.cached[task]
	handed, isHanded := p.handed[task]
	verified, isRemote := p.remote[task]
	result := p.results[task]
	p.mu.Unlock()
	if staged {
		return path, nil
	}
	directory := filepath.Join(p.work, task)
	path = filepath.Join(directory, slot)
	stage := func(materialize func() error) (string, error) {
		if err := os.MkdirAll(directory, 0700); err != nil {
			return "", err
		}
		if err := materialize(); err != nil {
			return "", err
		}
		p.mu.Lock()
		defer p.mu.Unlock()
		if p.local[task] == nil {
			p.local[task] = make(map[string]string)
		}
		p.local[task][slot] = path
		return path, nil
	}
	switch {
	case isCached:
		descriptor, ok := saved[slot]
		if !ok {
			return "", fmt.Errorf("%s has no output %q", task, slot)
		}
		return stage(func() error {
			if err := product.MaterializeLocal(ctx, descriptor, path); err != nil {
				return fmt.Errorf("stage %s output %s: %w", task, slot, err)
			}
			return nil
		})
	case isHanded:
		descriptor, ok := handed.Outputs[slot]
		if !ok {
			return "", fmt.Errorf("%s has no output %q", task, slot)
		}
		return stage(func() error {
			if err := p.handoff.Materialize(ctx, descriptor, path); err != nil {
				return fmt.Errorf("stage handed-off %s output %s: %w", task, slot, err)
			}
			return nil
		})
	case isRemote:
		descriptor, ok := verified.Outputs[slot]
		if !ok {
			return "", fmt.Errorf("%s has no output %q", task, slot)
		}
		return stage(func() error {
			started := time.Now()
			if err := product.MaterializeCached(ctx, p.Repository, descriptor, path); err != nil {
				return fmt.Errorf("fetch %s output %s: %w", task, slot, err)
			}
			p.mu.Lock()
			result.Timing.FetchSeconds += time.Since(started).Seconds()
			result.Timing.FetchedBytes += descriptor.Size
			p.mu.Unlock()
			return nil
		})
	}
	return "", fmt.Errorf("%s was not resolved", task)
}

func fileDigest(path string) (digest.Digest, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	return digest.FromReader(file)
}

func (p *planner) handoffResult(key string) (product.HandedResult, bool) {
	if p.handoff == nil {
		return product.HandedResult{}, false
	}
	return p.handoff.Result(key)
}

// share hands an executed result to the run's other jobs.
func (p *planner) share(ctx context.Context, t task.Task, key string, outputs map[string]string) error {
	packed := filepath.Join(p.work, t.Name+".handoff.tar")
	if err := product.Pack(key, t.Name, outputs, packed); err != nil {
		return err
	}
	defer os.Remove(packed)
	return p.Run.Put(ctx, "product-"+key, packed)
}

// failureName is the run artifact recording that this attempt could not
// produce key; a retried attempt waits afresh.
func (p *planner) failureName(key string) string {
	if p.Attempt == "" {
		return "failed-" + key
	}
	return "failed-" + p.Attempt + "-" + key
}

// shared fetches what another job of the run shared for key: its result, or
// why it failed.
func (p *planner) shared(ctx context.Context, key string) (bool, string, error) {
	packed := filepath.Join(p.work, key+".handoff.tar")
	defer os.Remove(packed)
	found, err := p.Run.Get(ctx, "product-"+key, packed)
	if err != nil || found {
		if found {
			err = p.handoff.Add(key, packed)
		}
		return found, "", err
	}
	reason := filepath.Join(p.work, key+".failure")
	defer os.Remove(reason)
	failed, err := p.Run.Get(ctx, p.failureName(key), reason)
	if err != nil || !failed {
		return false, "", err
	}
	data, err := os.ReadFile(reason)
	if err != nil {
		return false, "", err
	}
	return false, string(data), errSharedFailure
}

var errSharedFailure = errors.New("the job producing it failed")
