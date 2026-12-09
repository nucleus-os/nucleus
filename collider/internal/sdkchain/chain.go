// Package sdkchain resolves, builds, and publishes the SDK dependency chain
// that spans both roles: each role's Swift declarations, the Linux Skia
// artifact bundle, the macOS SDK snapshot export, and the snapshot check.
//
// A consumer's key reads the verified output digests of its producers, so the
// chain resolves products in dependency order and downloads a payload only
// when a key, an action, or a requested output reads its bytes.
package sdkchain

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"time"

	digest "github.com/opencontainers/go-digest"
	"oras.land/oras-go/v2/registry/remote"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// Options configure one resolution of the chain.
type Options struct {
	Workspace  string
	Repository *remote.Repository
	Verifier   *product.Verifier
	// FetchOnly forbids execution: every selected task must be a verified hit.
	FetchOnly bool
	// Publish pushes every executed result. The hosted workflow attests the
	// returned subjects.
	Publish bool
	// Swift is the owning role's Swift executable.
	Swift string
	// CheckPlatforms filters the snapshot check. Empty selects every platform.
	CheckPlatforms []string
	Explain        bool
	Log            io.Writer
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
	Inputs  json.RawMessage   `json:"inputs,omitempty"`
	Timing  Timing            `json:"timing"`
}

// Timing separates the costs the Phase 2 gate compares.
type Timing struct {
	LookupSeconds  float64 `json:"lookupSeconds"`
	ExecuteSeconds float64 `json:"executeSeconds,omitempty"`
	PublishSeconds float64 `json:"publishSeconds,omitempty"`
	FetchSeconds   float64 `json:"fetchSeconds,omitempty"`
	FetchedBytes   int64   `json:"fetchedBytes,omitempty"`
}

const (
	StateHit      = "hit"
	StateExecuted = "executed"
)

type task struct {
	name    string
	role    string
	needs   []string
	inputs  func(context.Context, *chain) (identity.Inputs, error)
	check   func(context.Context, *chain) error
	execute func(context.Context, *chain, string) (map[string]string, error)
}

type chain struct {
	Options
	baseline role.Baseline
	host     string
	prereqs  prerequisites
	work     string
	tasks    map[string]task
	results  map[string]*Result
	order    []string
	remote   map[string]product.VerifiedProduct
	local    map[string]map[string]string
}

type prerequisites struct {
	SkiaLinuxPrebuilt struct {
		Task     string `json:"task"`
		Manifest string `json:"manifest"`
	} `json:"skiaLinuxPrebuilt"`
	SkiaXCFramework struct {
		URL    string `json:"url"`
		SHA256 string `json:"sha256"`
	} `json:"skiaXCFramework"`
}

// Tasks lists the chain in dependency order.
func Tasks() []string {
	names := make([]string, 0, len(catalog))
	for _, task := range catalog {
		names = append(names, task.name)
	}
	return names
}

// Session holds the local outputs of one resolution until Close.
type Session struct{ chain *chain }

// Fetch returns a local copy of a task output, downloading a verified hit.
func (session Session) Fetch(ctx context.Context, task, slot string) (string, error) {
	return session.chain.fetch(ctx, task, slot)
}

// Close removes the session's local outputs.
func (session Session) Close() error {
	return os.RemoveAll(session.chain.work)
}

// Results reports every selected task in dependency order, including fetch
// costs incurred after Run returned.
func (session Session) Results() []Result {
	results := make([]Result, 0, len(session.chain.order))
	for _, name := range session.chain.order {
		results = append(results, *session.chain.results[name])
	}
	return results
}

// Run satisfies the targets and their dependencies. The caller reads the
// results from, and closes, the returned session.
func Run(ctx context.Context, options Options, targets []string) (*Session, error) {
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
	var prereqs prerequisites
	data, err := os.ReadFile(filepath.Join(options.Workspace, "collider", "prerequisites.json"))
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(data, &prereqs); err != nil {
		return nil, fmt.Errorf("decode collider/prerequisites.json: %w", err)
	}
	if err := os.MkdirAll(filepath.Join(options.Workspace, ".nucleus"), 0700); err != nil {
		return nil, err
	}
	work, err := os.MkdirTemp(filepath.Join(options.Workspace, ".nucleus"), "sdk-chain-*")
	if err != nil {
		return nil, err
	}
	c := &chain{
		Options: options, baseline: baseline, host: host, prereqs: prereqs, work: work,
		tasks:   make(map[string]task),
		results: make(map[string]*Result),
		remote:  make(map[string]product.VerifiedProduct),
		local:   make(map[string]map[string]string),
	}
	session := &Session{chain: c}
	for _, task := range catalog {
		c.tasks[task.name] = task
	}
	selected := make(map[string]bool)
	var visit func(string) error
	visit = func(name string) error {
		task, ok := c.tasks[name]
		if !ok {
			return fmt.Errorf("unknown SDK chain task %q (tasks: %v)", name, Tasks())
		}
		if selected[name] {
			return nil
		}
		selected[name] = true
		for _, need := range task.needs {
			if err := visit(need); err != nil {
				return err
			}
		}
		return nil
	}
	for _, target := range targets {
		if err := visit(target); err != nil {
			return session, err
		}
	}
	// A failure blocks its dependents. Independent tasks still resolve so one
	// run reports every failure.
	var failures []error
	failed := make(map[string]bool)
	for _, task := range catalog {
		if !selected[task.name] {
			continue
		}
		var blocked []string
		for _, need := range task.needs {
			if failed[need] {
				blocked = append(blocked, need)
			}
		}
		if len(blocked) > 0 {
			failed[task.name] = true
			c.results[task.name] = &Result{Task: task.name, Role: task.role, State: "blocked", Blocked: blocked}
			c.order = append(c.order, task.name)
			continue
		}
		result, err := c.resolve(ctx, task)
		if result == nil {
			result = &Result{Task: task.name, Role: task.role, State: "failed"}
			c.results[task.name] = result
		}
		c.order = append(c.order, task.name)
		if err != nil {
			failed[task.name] = true
			failures = append(failures, fmt.Errorf("%s: %w", task.name, err))
		}
	}
	return session, errors.Join(failures...)
}

func (c *chain) resolve(ctx context.Context, task task) (*Result, error) {
	inputs, err := task.inputs(ctx, c)
	if err != nil {
		return nil, fmt.Errorf("derive inputs: %w", err)
	}
	if inputs.Task != task.name || inputs.Role != task.role {
		return nil, fmt.Errorf("inputs name %s on %s", inputs.Task, inputs.Role)
	}
	key, encoded, err := inputs.Key()
	if err != nil {
		return nil, err
	}
	result := &Result{Task: task.name, Role: task.role, Key: key, Outputs: make(map[string]string)}
	c.results[task.name] = result
	if c.Explain {
		result.Inputs = encoded
	}

	started := time.Now()
	verified, err := c.Verifier.Lookup(ctx, c.Repository, key)
	result.Timing.LookupSeconds = time.Since(started).Seconds()
	switch {
	case err == nil:
		result.State = StateHit
		c.remote[task.name] = verified
		for slot, output := range verified.Outputs {
			result.Outputs[slot] = output.Digest.String()
		}
		c.log(result)
		return result, nil
	case errors.Is(err, product.ErrMissing):
		result.Miss = "missing"
	case errors.Is(err, product.ErrUnproven):
		result.Miss = "unproven"
	default:
		return result, fmt.Errorf("look up %s: %w", key, err)
	}
	result.State = "missing"
	if c.FetchOnly {
		return result, fmt.Errorf("product %s is %s; this run is fetch-only", key, result.Miss)
	}
	if task.role != c.host {
		return result, fmt.Errorf("product %s is %s; its producer runs on %s", key, result.Miss, task.role)
	}
	if err := c.baseline.Check(ctx, nil, false); err != nil {
		return result, err
	}
	if task.check != nil {
		if err := task.check(ctx, c); err != nil {
			return result, err
		}
	}
	directory := filepath.Join(c.work, task.name)
	if err := os.MkdirAll(directory, 0700); err != nil {
		return result, err
	}
	fmt.Fprintf(c.Log, "%-30s %s  executing (%s)\n", task.name, key[:12], result.Miss)
	started = time.Now()
	outputs, err := task.execute(ctx, c, directory)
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
	c.local[task.name] = outputs
	result.State = StateExecuted
	if c.Publish {
		started = time.Now()
		descriptor, err := product.Publish(ctx, c.Repository, key, published)
		result.Timing.PublishSeconds = time.Since(started).Seconds()
		if err != nil {
			return result, fmt.Errorf("publish: %w", err)
		}
		result.Subject = descriptor.Digest.String()
	}
	c.log(result)
	return result, nil
}

func (c *chain) log(result *Result) {
	detail := result.State
	if result.Miss != "" {
		detail += " after " + result.Miss + " lookup"
	}
	if result.Subject != "" {
		detail += ", published " + result.Subject
	}
	fmt.Fprintf(c.Log, "%-30s %s  %s\n", result.Task, result.Key[:12], detail)
}

// digest returns a producer's verified or produced output digest.
func (c *chain) digest(task, slot string) (string, error) {
	result, ok := c.results[task]
	if !ok {
		return "", fmt.Errorf("%s is not resolved", task)
	}
	sum, ok := result.Outputs[slot]
	if !ok {
		return "", fmt.Errorf("%s has no output %q", task, slot)
	}
	return sum, nil
}

func (c *chain) fetch(ctx context.Context, task, slot string) (string, error) {
	if path, ok := c.local[task][slot]; ok {
		return path, nil
	}
	verified, ok := c.remote[task]
	if !ok {
		return "", fmt.Errorf("%s was not resolved", task)
	}
	descriptor, ok := verified.Outputs[slot]
	if !ok {
		return "", fmt.Errorf("%s has no output %q", task, slot)
	}
	directory := filepath.Join(c.work, task)
	if err := os.MkdirAll(directory, 0700); err != nil {
		return "", err
	}
	path := filepath.Join(directory, slot)
	started := time.Now()
	if err := product.MaterializeCached(ctx, c.Repository, descriptor, path); err != nil {
		return "", fmt.Errorf("fetch %s output %s: %w", task, slot, err)
	}
	result := c.results[task]
	result.Timing.FetchSeconds += time.Since(started).Seconds()
	result.Timing.FetchedBytes += descriptor.Size
	if c.local[task] == nil {
		c.local[task] = make(map[string]string)
	}
	c.local[task][slot] = path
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
