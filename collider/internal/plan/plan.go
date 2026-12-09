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
	"io"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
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
	// Publish pushes every executed result. The hosted workflow attests the
	// returned subjects.
	Publish bool
	// Reproduce re-executes every selected task this host owns, hits
	// included, and requires each output to match the stored product's.
	Reproduce bool
	// DryRun resolves without executing: a miss reports that it would
	// execute, and its dependents that they wait on it.
	DryRun bool
	// Handoff answers misses of tasks another role produces with the
	// results an earlier job of the same contributor run exported.
	Handoff *product.Handoff
	// Test narrows the selected test tasks.
	Test task.TestSelection
	Log  io.Writer
}

// Result records how one task was satisfied.
type Result struct {
	Task    string            `json:"task"`
	Role    string            `json:"role"`
	Key     string            `json:"key"`
	State   string            `json:"state"`
	Miss    string            `json:"miss,omitempty"`
	Blocked []string          `json:"blocked,omitempty"`
	Outputs map[string]string `json:"outputs"`
	Subject string            `json:"subject,omitempty"`
	// Local marks a result keyed by this host's own toolchains, which differ
	// from the declared ones; Differences lists how. A local result is never
	// published.
	Local       bool     `json:"local,omitempty"`
	Differences []string `json:"differences,omitempty"`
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
	env     *task.Env
	host    string
	work    string
	tasks   map[string]task.Task
	results map[string]*Result
	order   []string
	remote  map[string]product.VerifiedProduct
	cached  map[string]product.LocalResult
	handed  map[string]product.HandedResult
	local   map[string]map[string]string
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

// Close removes the session's local outputs.
func (session Session) Close() error {
	return os.RemoveAll(session.planner.work)
}

// Export writes the results this host produced and did not publish, those
// keyed by the declared toolchains, to the handoff at directory, for the
// dependent jobs of the same contributor run.
func (session Session) Export(ctx context.Context, directory string) error {
	p := session.planner
	for _, name := range p.order {
		result := p.results[name]
		if result.Role != p.host || result.Local || result.Subject != "" ||
			(result.State != StateExecuted && result.State != StateCached) {
			continue
		}
		outputs := make(map[string]string, len(result.Outputs))
		for slot := range result.Outputs {
			path, err := p.fetch(ctx, name, slot)
			if err != nil {
				return err
			}
			outputs[slot] = path
		}
		if err := product.Export(directory, result.Key, name, outputs); err != nil {
			return err
		}
		fmt.Fprintf(p.Log, "%-30s %s  exported\n", name, result.Key[:12])
	}
	return nil
}

// Results reports every selected task in dependency order, including fetch
// costs incurred after Run returned.
func (session Session) Results() []Result {
	results := make([]Result, 0, len(session.planner.order))
	for _, name := range session.planner.order {
		results = append(results, *session.planner.results[name])
	}
	return results
}

// Run satisfies the tasks of catalog whose names match a pattern, with their
// dependencies. Patterns use path.Match syntax over task names. The caller
// reads the results from, and closes, the returned session.
func Run(ctx context.Context, options Options, catalog []task.Task, patterns []string) (*Session, error) {
	if options.Log == nil {
		options.Log = io.Discard
	}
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
	p := &planner{
		Options: options, host: host, work: work,
		tasks:   make(map[string]task.Task),
		results: make(map[string]*Result),
		remote:  make(map[string]product.VerifiedProduct),
		cached:  make(map[string]product.LocalResult),
		handed:  make(map[string]product.HandedResult),
		local:   make(map[string]map[string]string),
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
				if err := visit(t.Name); err != nil {
					return session, err
				}
			}
		}
		if !matched {
			return session, fmt.Errorf("no task matches %q", pattern)
		}
	}
	return session, p.resolveAll(ctx, catalog, selected)
}

// resolveAll resolves the selected tasks. The catalog lists producers before
// consumers. A failure blocks its dependents; independent tasks still resolve
// so one run reports every failure.
func (p *planner) resolveAll(ctx context.Context, catalog []task.Task, selected map[string]bool) error {
	var failures []error
	failed, pending := make(map[string]bool), make(map[string]bool)
	for _, t := range catalog {
		if !selected[t.Name] {
			continue
		}
		var blocked, waiting []string
		for _, need := range t.Needs {
			if _, resolved := p.results[need]; !resolved {
				return fmt.Errorf("%s needs %s, which the catalog lists after it", t.Name, need)
			}
			if failed[need] {
				blocked = append(blocked, need)
			}
			if pending[need] {
				waiting = append(waiting, need)
			}
		}
		p.order = append(p.order, t.Name)
		if len(blocked) == 0 && len(waiting) > 0 {
			// Its key reads outputs no run has produced yet.
			pending[t.Name] = true
			p.results[t.Name] = &Result{Task: t.Name, Role: t.Role, State: StateWaiting, Blocked: waiting}
			continue
		}
		if len(blocked) > 0 {
			failed[t.Name] = true
			p.results[t.Name] = &Result{Task: t.Name, Role: t.Role, State: StateBlocked, Blocked: blocked}
			continue
		}
		result, err := p.resolve(ctx, t)
		if result != nil && result.State == StatePending {
			pending[t.Name] = true
		}
		if result == nil {
			result = &Result{Task: t.Name, Role: t.Role}
			p.results[t.Name] = result
		}
		if err != nil {
			result.State = StateFailed
			failed[t.Name] = true
			failures = append(failures, fmt.Errorf("%s: %w", t.Name, err))
		}
	}
	return errors.Join(failures...)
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
	report := execution.NewReport(p.Log, nil, os.Getenv("GITHUB_ACTIONS") == "true")
	run, err := execution.Run(ctx, p.Workspace, converted, report)
	if run != "" {
		fmt.Fprintln(p.Log, "Run:", run)
	}
	return err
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
	result := &Result{Task: t.Name, Role: t.Role, Key: key, Outputs: make(map[string]string)}
	p.results[t.Name] = result
	result.Inputs = encoded

	started := time.Now()
	verified, err := p.lookup(ctx, key)
	result.Timing.LookupSeconds = time.Since(started).Seconds()
	var expected map[string]string
	switch {
	case err == nil:
		for slot, output := range verified.Outputs {
			result.Outputs[slot] = output.Digest.String()
		}
		if !p.Reproduce || t.Role != p.host {
			result.State = StateHit
			p.remote[t.Name] = verified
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
	if handed, ok := p.handoffResult(key); ok && t.Role != p.host && expected == nil {
		for slot, descriptor := range handed.Outputs {
			result.Outputs[slot] = descriptor.Digest.String()
		}
		result.State = StateHanded
		p.handed[t.Name] = handed
		p.log(result)
		return result, nil
	}
	if p.Reproduce && expected == nil {
		return result, fmt.Errorf("product %s is %s; reproduction compares against stored products", key, result.Miss)
	}
	if p.FetchOnly {
		return result, fmt.Errorf("product %s is %s; this run is fetch-only", key, result.Miss)
	}
	if t.Role != p.host {
		if p.DryRun {
			result.State = StatePending
			result.Miss += " here; " + t.Role + " produces it"
			p.log(result)
			return result, nil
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
			p.cached[t.Name] = saved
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
	p.local[t.Name] = outputs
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
		result.Subject = descriptor.Digest.String()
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
	if path, ok := p.local[task][slot]; ok {
		return path, nil
	}
	directory := filepath.Join(p.work, task)
	path := filepath.Join(directory, slot)
	if saved, ok := p.cached[task]; ok {
		descriptor, ok := saved[slot]
		if !ok {
			return "", fmt.Errorf("%s has no output %q", task, slot)
		}
		if err := os.MkdirAll(directory, 0700); err != nil {
			return "", err
		}
		if err := product.MaterializeLocal(ctx, descriptor, path); err != nil {
			return "", fmt.Errorf("stage %s output %s: %w", task, slot, err)
		}
		if p.local[task] == nil {
			p.local[task] = make(map[string]string)
		}
		p.local[task][slot] = path
		return path, nil
	}
	if handed, ok := p.handed[task]; ok {
		descriptor, ok := handed.Outputs[slot]
		if !ok {
			return "", fmt.Errorf("%s has no output %q", task, slot)
		}
		if err := os.MkdirAll(directory, 0700); err != nil {
			return "", err
		}
		if err := p.Handoff.Materialize(ctx, descriptor, path); err != nil {
			return "", fmt.Errorf("stage handed-off %s output %s: %w", task, slot, err)
		}
		if p.local[task] == nil {
			p.local[task] = make(map[string]string)
		}
		p.local[task][slot] = path
		return path, nil
	}
	verified, ok := p.remote[task]
	if !ok {
		return "", fmt.Errorf("%s was not resolved", task)
	}
	descriptor, ok := verified.Outputs[slot]
	if !ok {
		return "", fmt.Errorf("%s has no output %q", task, slot)
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return "", err
	}
	started := time.Now()
	if err := product.MaterializeCached(ctx, p.Repository, descriptor, path); err != nil {
		return "", fmt.Errorf("fetch %s output %s: %w", task, slot, err)
	}
	result := p.results[task]
	result.Timing.FetchSeconds += time.Since(started).Seconds()
	result.Timing.FetchedBytes += descriptor.Size
	if p.local[task] == nil {
		p.local[task] = make(map[string]string)
	}
	p.local[task][slot] = path
	return path, nil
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
	if p.Handoff == nil {
		return product.HandedResult{}, false
	}
	return p.Handoff.Result(key)
}
