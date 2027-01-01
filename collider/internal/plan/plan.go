// Package plan resolves, builds, and publishes a selection of tasks.
//
// A consumer's key reads the verified output digests of its producers, so the
// planner resolves products in dependency order and downloads a payload only
// when a key, an action, or a requested output reads its bytes.
package plan

import (
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"maps"
	"math/rand/v2"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	digest "github.com/opencontainers/go-digest"
	"oras.land/oras-go/v2/registry/remote"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/execution"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/explain"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/graph"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/hold"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/layout"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
)

// HostedPlan resolves the declared products before any role installs its
// toolchains. The planning job starts the run with no prior keys to check.
func HostedPlan() Options {
	return Options{DryRun: true, DeclaredKeys: true}
}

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
	// With Await it runs beside the jobs that build what it repeats: a task
	// whose product the store lacks executes at once and is compared with
	// the product once its job publishes it.
	Reproduce bool
	// Prove records each reproduction that matched in the repository,
	// signed with Signer: a later run that reuses the product then owes no
	// repetition of it.
	Prove bool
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
	// WaitForCI, when positive, makes a developer machine whose checkout is a
	// clean revision of main wait up to WaitForCI for a product the
	// protected CI run of that revision is still producing, instead of
	// building it.
	WaitForCI time.Duration
	// Attempt names the hosted run attempt, RUN-ATTEMPT, whose jobs divide
	// the work. A job that cannot produce a task it names records the
	// failure for the attempt, and a job awaiting that product stops.
	Attempt string
	// Producers names the attempt's job that produces each task, and Ended
	// answers how each job that ended did. A job that never starts records
	// no failure, so a wait also stops once the task's producer has ended.
	Producers map[string]string
	Ended     func(ctx context.Context) (map[string]string, error)
	// Job names this run among the attempt's jobs, in its record.
	Job string
	// Image names a hosted runner's image and its version, in the run's
	// record. It enters no key.
	Image string
	// Shared names products this job exchanges with another scheduled job.
	// A job that shares with its run shares only these: what another job
	// reads, or what this one reads of another's.
	Shared []string
	// DeclaredKeys keeps this host's tasks under the keys of the declared
	// toolchains even where its own differ, as in a CI job that plans before
	// it installs them. Publish and Reproduce imply it.
	DeclaredKeys bool
	// Expect holds each task's key as another host derived it, which this
	// host must derive too: every role computes every key alike. It goes
	// with DeclaredKeys, since a host's own keys match no other's.
	Expect map[string]string
	// Test narrows the selected test tasks.
	Test task.TestSelection
	// LaneSkips narrows only the named lanes, for both identity and execution.
	LaneSkips map[string][]string
	// FailFast is local changed-debug iteration. The first failed task
	// stops independent work without cancelling the run record.
	FailFast bool
	// Confirm asks the user before a run executes a task that interrupts
	// them, naming it; it answers whether the user is at the machine, or
	// an error when the task must not run. Nil refuses every such task.
	Confirm func(task.Task) (attended bool, err error)
	Log     io.Writer
}

// Result records how one task was satisfied.
type Result struct {
	Task  string `json:"task"`
	Role  string `json:"role"`
	Key   string `json:"key"`
	State string `json:"state"`
	// Miss is why the product store had no product for the key: missing, or
	// unproven when its tag names a manifest without a valid proof.
	Miss string `json:"miss,omitempty"`
	// Cause is why a task that executes, or would, reuses nothing: one of
	// the Cause constants. Changed lists the first inputs that differ from
	// the identity this checkout last accepted for the task.
	Cause   string   `json:"cause,omitempty"`
	Changed []string `json:"changed,omitempty"`
	Blocked []string `json:"blocked,omitempty"`
	// Error says why a failed task failed.
	Error   string            `json:"error,omitempty"`
	Outputs map[string]string `json:"outputs"`
	// Subject is the digest of the product's manifest under the key: the
	// one this run published, or the stored one it verified and a hit, a
	// reproduction or a divergence stands on.
	Subject string `json:"subject,omitempty"`
	// Local marks a result keyed by this host's own toolchains, which differ
	// from the declared ones; Differences lists how. A local result is never
	// published.
	Local       bool     `json:"local,omitempty"`
	Differences []string `json:"differences,omitempty"`
	// Awaited marks a task another job produces for this run.
	Awaited bool `json:"awaited,omitempty"`
	// Diverged lists the outputs a reproduction rebuilt differently from
	// the stored product. The task failed, Outputs are the stored product's,
	// and that product serves the task's consumers, so each of them is
	// judged on its own.
	Diverged []string `json:"diverged,omitempty"`
	// Inputs are the canonical inputs the key hashes, and Reads the producer
	// outputs whose digests they consumed.
	Inputs json.RawMessage `json:"inputs,omitempty"`
	Reads  []trace.Read    `json:"reads,omitempty"`
	Timing Timing          `json:"timing"`
}

// Timing separates what a task's resolution spent its time on. The run's
// trace holds the same spans with when each began and ended.
type Timing struct {
	// PrerequisiteSeconds is the wait for usable inputs.
	PrerequisiteSeconds float64 `json:"prerequisiteSeconds,omitempty"`
	// IdentitySeconds derived the inputs and the key.
	IdentitySeconds float64 `json:"identitySeconds,omitempty"`
	// HostSeconds compared this host's toolchains with the declared ones.
	HostSeconds float64 `json:"hostSeconds,omitempty"`
	// LookupSeconds resolved the key on the product store, VerifySeconds
	// verified its proof and metadata, and LocalLookupSeconds looked it up
	// among this account's results.
	LookupSeconds      float64 `json:"lookupSeconds"`
	VerifySeconds      float64 `json:"verifySeconds,omitempty"`
	LocalLookupSeconds float64 `json:"localLookupSeconds,omitempty"`
	// AwaitSeconds is how long the task waited for another job's product.
	AwaitSeconds float64 `json:"awaitSeconds,omitempty"`
	// HoldSeconds waited for the checkout or a machine resource.
	HoldSeconds    float64 `json:"holdSeconds,omitempty"`
	ExecuteSeconds float64 `json:"executeSeconds,omitempty"`
	// StoreSeconds digested the outputs and admitted them to the account
	// cache.
	StoreSeconds float64 `json:"storeSeconds,omitempty"`
	// UploadSeconds staged untagged blobs. CommitWaitSeconds waited for
	// prerequisites to finish publication before certifying this task.
	UploadSeconds     float64 `json:"uploadSeconds,omitempty"`
	CommitWaitSeconds float64 `json:"commitWaitSeconds,omitempty"`
	// PublishSeconds tagged and proved the product, SignSeconds of it
	// proving; ShareSeconds handed the result to the run's other jobs.
	PublishSeconds float64 `json:"publishSeconds,omitempty"`
	SignSeconds    float64 `json:"signSeconds,omitempty"`
	ShareSeconds   float64 `json:"shareSeconds,omitempty"`
	// FetchSeconds and FetchedBytes are the transfers of the task's outputs
	// from the product store, and ExtractSeconds the extraction of its tree.
	FetchSeconds   float64 `json:"fetchSeconds,omitempty"`
	FetchedBytes   int64   `json:"fetchedBytes,omitempty"`
	ExtractSeconds float64 `json:"extractSeconds,omitempty"`
}

// Why a task that executes reuses nothing.
const (
	// CauseAbsent: nothing here or on the store ever held the key, and the
	// checkout remembers no earlier identity of the task.
	CauseAbsent = "absent"
	// CauseChanged: the key differs from the one this checkout last accepted.
	CauseChanged = "changed"
	// CauseEvicted: this account held the key's result and the cache
	// reclaimed it.
	CauseEvicted = "evicted"
	// CauseUntrusted: the store names a product for the key that has no
	// valid proof.
	CauseUntrusted = "untrusted"
	// CauseUnavailable: the store could not be asked.
	CauseUnavailable = "unavailable"
	// CauseReproducing: the run re-executes to compare with the store.
	CauseReproducing = "reproducing"
)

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
	StateCancelled  = "cancelled"
	StateUnstarted  = "unstarted"
)

type planner struct {
	Options
	publisher publisher
	env       *task.Env
	baseline  role.Baseline
	host      string
	// kept is the directory of what this resolution keeps until it closes,
	// and leave gives the directory up.
	kept  string
	leave func()
	// admitted says the command holds the checkout and has emptied its
	// task directories, which are the command's until it vacates them.
	admission  sync.Mutex
	admitted   bool
	staged     stagedFiles
	tasks      map[string]task.Task
	order      []string
	priority   map[string]int
	testable   map[string]bool
	interfaces []cache.Lease
	// ready closes when a task's outputs are usable, and early opens when
	// those it hands on are. following are the needs a task starts on early.
	// resolveAll fills all three before it starts a task.
	ready     map[string]chan struct{}
	early     map[string]*opening
	following map[string][]string
	named     map[string]bool
	report    *execution.Report
	started   time.Time
	// handoff holds what the run's other jobs shared, with Run.
	handoff *product.Handoff

	// mu guards the maps below and the session; tasks resolve concurrently.
	mu      sync.Mutex
	results map[string]*Result
	remote  map[string]product.VerifiedProduct
	cached  map[string]product.HeldResult
	handed  map[string]product.HandedResult
	local   map[string]map[string]string
	// offered holds the digests of what each task handed on early.
	offered map[string]map[string]string
	// fetching serializes the fetches of one task's outputs.
	fetching map[string]*sync.Mutex
	trees    map[string]*sync.Mutex
	treeUse  treeLease
	// pinned is the checkout's environment, and environments the account's
	// copy of each of its trees the command read, by name.
	pinned       pinnedEnvironment
	environments map[string]*environmentTree
	// recipes holds each recipe's sources, read once.
	recipes map[recipeOf]*recipeRead
	session *execution.Session
	// record streams each settled result into the run's directory.
	record *resultStream
	// poll caps the backoff before jitter.
	poll time.Duration
	// producing finds the protected CI run still producing the checkout's
	// revision; once caches its answer.
	producing func(ctx context.Context) (cirun.Run, bool)
	once      sync.Once
	ci        cirun.Run
	building  bool
	// ended is the last answer of Ended, which every wait reads, and
	// endedAt when it was asked.
	endedMu sync.Mutex
	ended   map[string]string
	endedAt time.Time
	// activity measures the time the run waited for other jobs with
	// nothing of its own executing.
	activity activity
	// lookup finds a key's verified product, materialize stages one of its
	// outputs, and observe reads this host's tool facts.
	lookup      func(ctx context.Context, key string) (product.VerifiedProduct, error)
	materialize func(ctx context.Context, output oci.Descriptor, destination string) error
	observe     func(ctx context.Context, t task.Task, declared map[string]string) (map[string]string, []string, error)
	// sandboxed says why this host cannot start its role's build actions,
	// in a root on Linux, under a profile on macOS and in a container on
	// Windows, once for the resolution. No task of the role starts before it
	// has answered.
	sandboxed func(ctx context.Context) error
}

// Session holds the local outputs of one resolution until Close.
type Session struct{ planner *planner }

// Fetch returns a local copy of a task output, downloading a verified hit.
func (session Session) Fetch(ctx context.Context, task, slot string) (string, error) {
	return session.planner.fetch(ctx, task, slot)
}

// Env is the environment tasks of this resolution run in, reading its
// resolved outputs.
func (session Session) Env() *task.Env { return session.planner.env }

// RunStore keeps files under names for the jobs of one run.
type RunStore interface {
	Put(ctx context.Context, name, path string) error
	Get(ctx context.Context, name, destination string) (bool, error)
}

// Close removes the session's local outputs and releases its checkout trees
// and what it held of the account cache.
func (session Session) Close() error {
	p := session.planner
	for _, lease := range p.interfaces {
		lease.Release()
	}
	p.mu.Lock()
	for _, held := range p.cached {
		held.Release()
	}
	for _, tree := range p.environments {
		if tree.err == nil && tree.path != "" {
			tree.lease.Release()
		}
	}
	p.mu.Unlock()
	err := os.RemoveAll(p.kept)
	if p.leave != nil {
		p.leave()
	}
	if reclaim := p.treeUse.close(extractedBudget); reclaim != nil {
		fmt.Fprintf(p.Log, "warning: reclaim extracted trees: %v\n", reclaim)
		err = errors.Join(err, reclaim)
	}
	return err
}

// Stored is the verified product the resolution found in the repository
// for a task, when it found one, with the manifest that holds it.
func (session Session) Stored(task string) (product.VerifiedProduct, bool) {
	p := session.planner
	p.mu.Lock()
	defer p.mu.Unlock()
	verified, found := p.remote[task]
	return verified, found
}

// Produced returns the digests of the outputs held for key, by slot, from
// this account's results or the product store, or none when neither has it.
func (session Session) Produced(ctx context.Context, key string) (map[string]string, error) {
	local, err := product.Recorded(ctx, key)
	if err != nil {
		return nil, err
	}
	outputs := map[string]string{}
	if local != nil {
		for slot, descriptor := range local {
			outputs[slot] = descriptor.Digest.String()
		}
		return outputs, nil
	}
	verified, err := session.planner.lookup(ctx, key)
	if errors.Is(err, product.ErrMissing) || errors.Is(err, product.ErrUnproven) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	for slot, output := range verified.Outputs {
		outputs[slot] = output.Digest.String()
	}
	return outputs, nil
}

// Results reports every selected task in dependency order, including fetch
// costs incurred after Run returned.
func (session Session) Results() []Result {
	p := session.planner
	p.mu.Lock()
	defer p.mu.Unlock()
	results := make([]Result, 0, len(p.order))
	for _, name := range p.order {
		// A task a failed run never reached has no result.
		if result := p.results[name]; result != nil {
			results = append(results, *result)
		}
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
	kept, leave, err := claimOutputs(options.Workspace)
	if err != nil {
		return nil, err
	}
	p := newPlanner(options, host, baseline, kept)
	p.leave = leave
	probe := sandboxed
	switch host {
	case role.MacOS:
		// A run that holds the role's declared keys builds what other
		// hosts fetch, so it needs the sealed system those keys assume. Any
		// other run on an unsealed host builds under keys of its own.
		probe = func(ctx context.Context) error { return thisMac.confined(ctx, options.declaredKeys()) }
	case role.Windows:
		probe = func(ctx context.Context) error { return contained(ctx, options.Workspace) }
	}
	var once sync.Once
	var lacking error
	p.sandboxed = func(ctx context.Context) error {
		once.Do(func() { lacking = probe(ctx) })
		return lacking
	}
	if os.Getenv("GITHUB_ACTIONS") != "true" {
		p.producing = func(ctx context.Context) (cirun.Run, bool) {
			return producingRevision(ctx, options.Workspace)
		}
	}
	session := &Session{planner: p}
	selected, err := p.selectTasks(catalog, patterns)
	if err != nil {
		return session, err
	}
	// Reading sources and resolving keys runs git and hashes files, so a
	// command starts it only while no run has the machine alone. Once it
	// starts, its actions take turns with such a run as every action does.
	if err := p.awaitMachine(ctx); err != nil {
		return session, err
	}
	if options.DryRun {
		// A plan executes nothing, so it reads each selection of sources
		// once, however many tasks select it.
		ctx = identity.WithSnapshot(ctx)
	}
	var reserve context.Context
	if !options.DryRun {
		var stopRun context.CancelCauseFunc
		if p.host == role.Linux && p.Job != "" && p.Reproduce {
			reserve, stopRun = context.WithCancelCause(ctx)
			defer stopRun(nil)
			ctx = reserve
		}
		// A run that executes nothing still leaves its record.
		if _, err := p.open(ctx); err != nil {
			return session, err
		}
		stop := p.samplePressure(stopRun)
		defer stop()
		// The checkout remembers identities only for tasks that exist.
		declared := make(map[string]bool, len(catalog))
		for _, t := range catalog {
			declared[t.Name] = true
		}
		if err := explain.Forget(p.Workspace, func(name string) bool { return !declared[name] }); err != nil {
			return session, err
		}
	}
	stopDisk := func() {}
	if reserve != nil {
		stopDisk = p.monitorDisk()
	}
	err = p.resolveAll(ctx, catalog, selected)
	stopDisk()
	err = p.conclude(ctx, catalog, selected, err)
	if reserve != nil && errors.Is(context.Cause(reserve), errDiskReserve) {
		err = errors.Join(context.Cause(reserve), err)
	}
	return session, err
}

var errDiskReserve = errors.New("reproduction reached the 5 GiB disk reserve")

// Leave space for the final trace and the worker's own diagnostics. Zero
// means the platform could not sample this path.
func checkReserve(pressure trace.Pressure) error {
	for _, free := range []int64{pressure.CheckoutFreeKB, pressure.CacheFreeKB} {
		if free > 0 && free < 5<<20 {
			return fmt.Errorf("%w (%d MiB free)", errDiskReserve, free/1024)
		}
	}
	return nil
}

// samplePressure records the machine's pressure now and every half minute
// until the returned function, which records it once more.
func (p *planner) samplePressure(stopRun context.CancelCauseFunc) func() {
	account, _ := cache.Root()
	sample := func() {
		pressure := trace.Sample(p.Workspace, account)
		p.trace().Emit(trace.Event{Kind: trace.KindPressure, Pressure: &pressure, Executing: p.activity.running()})
		if stopRun != nil {
			if err := checkReserve(pressure); err != nil {
				stopRun(err)
			}
		}
	}
	sample()
	done := make(chan struct{})
	var wait sync.WaitGroup
	wait.Go(func() {
		ticker := time.NewTicker(30 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				sample()
			case <-done:
				sample()
				return
			}
		}
	})
	return func() {
		close(done)
		wait.Wait()
	}
}

// interrupted reports whether the command or its run was stopped. A signal
// cancels the run and leaves the command's own context alone, so that the
// command still concludes and records what the run completed.
func (p *planner) interrupted(ctx context.Context) bool {
	if ctx.Err() != nil {
		return true
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.session != nil && p.session.Context().Err() != nil
}

// trace is the run's trace, or nil while the run keeps no record.
func (p *planner) trace() *trace.Recorder {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.session == nil {
		return nil
	}
	return p.session.Trace()
}

// header describes this run for its trace.
func (p *planner) header(ctx context.Context) trace.Header {
	header := trace.Header{Host: p.host, Attempt: p.Attempt, Job: p.Job, Image: p.Image, Seed: p.Test.Seed}
	header.OS, header.Kernel = trace.Machine()
	header.Processor = trace.Processor()
	git := func(args ...string) (string, error) {
		output, err := exec.CommandContext(ctx, "git", append([]string{"-C", p.Workspace}, args...)...).Output()
		return strings.TrimSpace(string(output)), err
	}
	if revision, err := git("rev-parse", "HEAD"); err == nil {
		header.Revision = revision
		if _, err := git("diff", "--quiet", "HEAD", "--"); err != nil {
			header.Revision += "+changes"
		}
	}
	for _, mode := range []struct {
		name string
		on   bool
	}{
		{"publish", p.Publish}, {"share", p.Run != nil}, {"fetch-only", p.FetchOnly},
		{"reproduce", p.Reproduce}, {"prove", p.Prove}, {"await", p.Await > 0},
	} {
		if mode.on {
			header.Mode = append(header.Mode, mode.name)
		}
	}
	return header
}

// selectTasks registers catalog and selects the tasks patterns name, with
// their dependencies. A task that interrupts the user is selected only by
// its exact name, and only once Confirm agrees.
func (p *planner) selectTasks(catalog []task.Task, patterns []string) (map[string]bool, error) {
	for _, t := range catalog {
		if _, exists := p.tasks[t.Name]; exists {
			return nil, fmt.Errorf("the catalog declares %s twice", t.Name)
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
				return nil, fmt.Errorf("task pattern %q: %w", pattern, err)
			}
			// A task that interrupts the user runs only when named.
			if ok && t.Interrupts != "" && pattern != t.Name {
				continue
			}
			if ok {
				matched = true
				p.named[t.Name] = true
				if err := visit(t.Name); err != nil {
					return nil, err
				}
			}
		}
		if !matched {
			return nil, fmt.Errorf("no task matches %q", pattern)
		}
	}
	if p.Producers != nil && (p.Publish || p.Run != nil) && !p.Reproduce {
		if err := checkAssignment(p.Job, p.Producers, p.named); err != nil {
			return nil, err
		}
	}
	for _, t := range catalog {
		if !selected[t.Name] || t.Interrupts == "" || p.DryRun {
			continue
		}
		if p.Confirm == nil {
			return nil, fmt.Errorf("%s takes over %s, and nothing confirmed it", t.Name, t.Interrupts)
		}
		attended, err := p.Confirm(t)
		if err != nil {
			return nil, err
		}
		p.env.Attended = p.env.Attended || attended
	}
	return selected, nil
}

// checkAssignment compares explicit build roots after pattern expansion.
// Dependencies owned by other jobs remain available as read-only inputs.
func checkAssignment(job string, owners map[string]string, roots map[string]bool) error {
	for name := range roots {
		if job == "" || owners[name] != job {
			return fmt.Errorf("job %q cannot produce %s assigned to %q", job, name, owners[name])
		}
	}
	for name, owner := range owners {
		if owner == job && !roots[name] {
			return fmt.Errorf("job %q omitted assigned task %s", job, name)
		}
	}
	return nil
}

// conclude ends a resolution that returned err: it records the run's
// outcomes, closes its execution, and reports every failure and what it
// blocked.
func (p *planner) conclude(ctx context.Context, catalog []task.Task, selected map[string]bool, err error) error {
	var closed error
	var outcomes []execution.Outcome
	if !p.interrupted(ctx) {
		// An interrupted run stopped its tasks; it did not fail them.
		outcomes = p.outcomes(catalog, selected)
	}
	run := ""
	if p.session != nil {
		p.session.Conclude(outcomes)
		closed = errors.Join(p.vacate(), p.record.close(), p.session.Close())
		run = filepath.Base(p.session.Dir())
		if p.report.Actions {
			fmt.Fprintln(p.Log, "Run:", p.session.Dir())
		} else {
			counts := make(map[string]int)
			for _, result := range p.results {
				counts[result.State]++
			}
			var parts []string
			for _, state := range slices.Sorted(maps.Keys(counts)) {
				parts = append(parts, fmt.Sprintf("%d %s", counts[state], state))
			}
			fmt.Fprintf(p.Log, "Run: %s · %s · tasks: %s\n", run, time.Since(p.started).Round(time.Millisecond), strings.Join(parts, ", "))
		}
	}
	if failure := p.reportOutcomes(outcomes, run); failure != nil {
		// The report named every failure; the error only counts them.
		err = failure
	}
	err = errors.Join(err, closed)
	if path := os.Getenv("GITHUB_STEP_SUMMARY"); path != "" && !p.DryRun {
		err = errors.Join(err, p.appendSummary(path, catalog, selected, outcomes))
	}
	return err
}

// Failures is a run whose tasks failed, which Run has already reported with
// the tasks they blocked; its message only counts them.
type Failures struct {
	Failed, Blocked int
	err             error
}

func (failures *Failures) Error() string {
	text := fmt.Sprintf("%d %s failed", failures.Failed, plural(failures.Failed, "task", "tasks"))
	if failures.Blocked > 0 {
		text += fmt.Sprintf(" and blocked %d more", failures.Blocked)
	}
	return text
}

// Unwrap is each failed task's error.
func (failures *Failures) Unwrap() error { return failures.err }

func plural(count int, one, many string) string {
	if count == 1 {
		return one
	}
	return many
}

// outcomes are the selected tasks that failed or were blocked, in catalog
// order, each blocked one with the failed tasks behind it.
func (p *planner) outcomes(catalog []task.Task, selected map[string]bool) []execution.Outcome {
	p.mu.Lock()
	defer p.mu.Unlock()
	causes := map[string][]string{}
	var behind func(name string) []string
	behind = func(name string) []string {
		if found, ok := causes[name]; ok {
			return found
		}
		var found []string
		for _, need := range p.results[name].Blocked {
			switch p.results[need].State {
			case StateFailed:
				found = append(found, need)
			case StateBlocked:
				found = append(found, behind(need)...)
			}
		}
		slices.Sort(found)
		found = slices.Compact(found)
		causes[name] = found
		return found
	}
	var outcomes []execution.Outcome
	for _, t := range catalog {
		result := p.results[t.Name]
		if !selected[t.Name] || result == nil {
			continue
		}
		switch result.State {
		case StateFailed:
			log, _ := p.report.Failure(t.Name)
			outcomes = append(outcomes, execution.Outcome{Task: t.Name, State: StateFailed, Error: result.Error, Log: log})
		case StateBlocked:
			outcomes = append(outcomes, execution.Outcome{
				Task: t.Name, State: StateBlocked, Blocked: result.Blocked, Causes: behind(t.Name),
			})
		}
	}
	return outcomes
}

// reportOutcomes ends the console's output with each failed task, its reason
// and the command that prints its log, then the tasks each failure blocked;
// on Actions, a task that failed outside any action gets its annotation
// here. It returns the run's failure, or nil when no task failed.
func (p *planner) reportOutcomes(outcomes []execution.Outcome, run string) error {
	var failed, blocked int
	var errs []error
	for _, outcome := range outcomes {
		if outcome.State == StateFailed {
			failed++
			errs = append(errs, fmt.Errorf("%s: %s", outcome.Task, outcome.Error))
		} else {
			blocked++
		}
	}
	if failed == 0 {
		return nil
	}
	var text strings.Builder
	fmt.Fprintf(&text, "%d failed", failed)
	if blocked > 0 {
		fmt.Fprintf(&text, ", %d blocked", blocked)
	}
	text.WriteString(":\n")
	for _, outcome := range outcomes {
		if outcome.State != StateFailed {
			continue
		}
		fmt.Fprintf(&text, "  %s failed: %s\n", outcome.Task, outcome.Error)
		if outcome.Log != "" && run != "" {
			fmt.Fprintf(&text, "    collider logs %s %s\n", run, outcome.Log)
		}
	}
	for _, cause := range blockedPerCause(outcomes) {
		fmt.Fprintf(&text, "  %d blocked by %s\n", cause.count, strings.Join(cause.failed, ", "))
	}
	if p.report.Actions {
		for _, outcome := range outcomes {
			if outcome.State == StateFailed && outcome.Log == "" {
				fmt.Fprintf(&text, "::error title=%s::%s: %s\n", outcome.Task, outcome.Task,
					strings.ReplaceAll(outcome.Error, "\n", "%0A"))
			}
		}
	}
	fmt.Fprint(p.Log, text.String())
	return &Failures{Failed: failed, Blocked: blocked, err: errors.Join(errs...)}
}

// cause is the failed tasks behind some blocked tasks, and how many.
type cause struct {
	failed []string
	count  int
}

// blockedPerCause counts the blocked tasks behind each set of failed tasks,
// the most blocked first.
func blockedPerCause(outcomes []execution.Outcome) []cause {
	index := map[string]int{}
	var causes []cause
	for _, outcome := range outcomes {
		if outcome.State != StateBlocked {
			continue
		}
		key := strings.Join(outcome.Causes, "\x00")
		if i, ok := index[key]; ok {
			causes[i].count++
			continue
		}
		index[key] = len(causes)
		causes = append(causes, cause{failed: outcome.Causes, count: 1})
	}
	slices.SortStableFunc(causes, func(a, b cause) int { return b.count - a.count })
	return causes
}

// appendSummary adds the run's tasks to the job summary: each task's state,
// key, and time, then the end of every failure's output.
func (p *planner) appendSummary(path string, catalog []task.Task, selected map[string]bool, outcomes []execution.Outcome) error {
	var text strings.Builder
	text.WriteString("### Collider\n\n| Task | State | Key | Time | Waited |\n| --- | --- | --- | --- | --- |\n")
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
		if seconds := timing.LookupSeconds + timing.ExecuteSeconds + timing.UploadSeconds + timing.PublishSeconds + timing.FetchSeconds; seconds >= 0.05 {
			elapsed = duration(seconds)
		}
		waited := ""
		if seconds := timing.AwaitSeconds + timing.CommitWaitSeconds; seconds >= 0.05 {
			waited = duration(seconds)
		}
		fmt.Fprintf(&text, "| `%s` | %s | %s | %s | %s |\n", t.Name, state, key, elapsed, waited)
		if result.State == StateFailed {
			failed = append(failed, result)
		}
	}
	if causes := blockedPerCause(outcomes); len(causes) > 0 {
		text.WriteString("\n")
		for _, cause := range causes {
			fmt.Fprintf(&text, "- %d blocked by `%s`\n", cause.count, strings.Join(cause.failed, "`, `"))
		}
	}
	if idle := p.activity.idle(); idle >= time.Second {
		fmt.Fprintf(&text, "\nThis job spent %s waiting for other jobs' products with none of its own tasks executing.\n", duration(idle.Seconds()))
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
func newPlanner(options Options, host string, baseline role.Baseline, kept string) *planner {
	if options.Log == nil {
		options.Log = io.Discard
	}
	report := execution.NewReport(options.Log, os.Getenv("GITHUB_ACTIONS") == "true")
	report.Workspace = options.Workspace
	options.Log = report.Notes()
	p := &planner{
		Options: options, host: host, baseline: baseline, kept: kept, report: report, started: time.Now(),
		tasks:        make(map[string]task.Task),
		named:        make(map[string]bool),
		results:      make(map[string]*Result),
		remote:       make(map[string]product.VerifiedProduct),
		cached:       make(map[string]product.HeldResult),
		handed:       make(map[string]product.HandedResult),
		local:        make(map[string]map[string]string),
		offered:      make(map[string]map[string]string),
		early:        make(map[string]*opening),
		following:    make(map[string][]string),
		fetching:     make(map[string]*sync.Mutex),
		trees:        make(map[string]*sync.Mutex),
		environments: make(map[string]*environmentTree),
		recipes:      make(map[recipeOf]*recipeRead),
		poll:         20 * time.Second,
	}
	if options.Run != nil {
		p.handoff = product.NewHandoff(filepath.Join(kept, "handoff"))
	}
	if options.Publish || options.Prove {
		p.publisher = protectedPublisher(options)
	}
	p.lookup = func(ctx context.Context, key string) (product.VerifiedProduct, error) {
		return options.Verifier.Lookup(ctx, options.Repository, key)
	}
	p.materialize = func(ctx context.Context, output oci.Descriptor, destination string) error {
		return product.MaterializeCached(ctx, options.Repository, output, destination)
	}
	installed := new(packages)
	sealed := sync.OnceValue(func() bool { return thisMac.sealed(context.Background()) })
	p.observe = func(ctx context.Context, t task.Task, declared map[string]string) (map[string]string, []string, error) {
		return observe(ctx, baseline, t, declared, installed.installed, func(context.Context) bool { return sealed() })
	}
	p.env = p.environment("", nil)
	return p
}

// environment is what the planner gives the task consumer while it
// resolves and runs: the outputs it fetches, the trees it extracts, and the
// actions it executes are recorded as its work, and the digests it reads
// are kept in reads, when given, as what its key consumed. The environment
// of no task serves the command itself.
func (p *planner) environment(consumer string, reads *[]trace.Read) *task.Env {
	env := &task.Env{
		Workspace: p.Workspace, Baseline: p.baseline, Log: p.Log, Test: p.Test,
		// Only a run that keeps its outputs hands any on.
		Offer: func(map[string]string) error { return nil },
		Digest: func(producer, slot string) (string, error) {
			if err := declares(p.tasks[consumer], producer, slot); err != nil {
				return "", err
			}
			digest, err := p.digest(producer, slot)
			if err == nil && reads != nil {
				p.mu.Lock()
				read := trace.Read{Producer: producer, Slot: slot, Digest: digest}
				if !slices.Contains(*reads, read) {
					*reads = append(*reads, read)
				}
				p.mu.Unlock()
			}
			return digest, err
		},
		Fetch: func(ctx context.Context, producer, slot string) (string, error) {
			if err := declares(p.tasks[consumer], producer, slot); err != nil {
				return "", err
			}
			return p.fetchFor(ctx, consumer, producer, slot)
		},
		Tree: func(ctx context.Context, producer string) (string, error) {
			return p.treeFor(ctx, consumer, producer)
		},
		Declared: p.declared,
		Environment: func(ctx context.Context, tree string) (string, error) {
			return p.environmentFor(ctx, consumer, tree)
		},
		Execute: func(ctx context.Context, actions []task.Action) error {
			return p.execute(ctx, consumer, actions)
		},
	}
	if p.env != nil {
		env.Attended = p.env.Attended
	}
	if skips := p.LaneSkips[consumer]; len(skips) != 0 {
		env.Test.Skips = slices.Concat(env.Test.Skips, skips)
	}
	return env
}

// treeFor extracts a producer's "tree" output once per digest at a stable
// path in the checkout, as consumer's work. Tasks resolving at once that
// read one tree extract it once, and each extraction stages apart, so
// neither another command nor a killed one leaves a partial tree in place.
func (p *planner) treeFor(ctx context.Context, consumer, producer string) (string, error) {
	digest, err := p.digest(producer, "tree")
	if err != nil {
		return "", err
	}
	directory := layout.Tree(p.Workspace, digest)
	if err := p.treeUse.acquire(filepath.Dir(directory)); err != nil {
		return "", err
	}
	p.mu.Lock()
	lock, ok := p.trees[directory]
	if !ok {
		lock = new(sync.Mutex)
		p.trees[directory] = lock
	}
	p.mu.Unlock()
	lock.Lock()
	defer lock.Unlock()
	if _, err := os.Stat(directory); err == nil {
		now := time.Now()
		_ = os.Chtimes(directory, now, now)
		return directory, nil
	}
	tree, err := p.fetchFor(ctx, consumer, producer, "tree")
	if err != nil {
		return "", err
	}
	staging, err := os.MkdirTemp(filepath.Dir(directory), filepath.Base(directory)+".partial-*")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(staging)
	extracted := filepath.Join(staging, "tree")
	extracting := p.begin(producer, trace.SpanExtract, trace.Event{For: consumer})
	err = archive.Extract(tree, extracted)
	elapsed := extracting.end(ctx, err, trace.Event{})
	p.mu.Lock()
	if result := p.results[producer]; result != nil {
		result.Timing.ExtractSeconds += elapsed
	}
	p.mu.Unlock()
	if err != nil {
		return "", err
	}
	if err := os.Rename(extracted, directory); err != nil {
		// Another command extracted the same digest first.
		if _, statErr := os.Stat(directory); statErr == nil {
			return directory, nil
		}
		return "", err
	}
	return directory, nil
}

var errFirstFailure = errors.New("stopped after the first failure")

// resolveAll starts local work when its inputs are ready. Publication and
// other jobs still depend on final success. The catalog lists producers
// before consumers, the order in which results are reported.
// A failure blocks its dependents. Only local iteration cancels other work.
func (p *planner) resolveAll(ctx context.Context, catalog []task.Task, selected map[string]bool) error {
	recordContext := ctx
	var stop context.CancelCauseFunc
	if p.FailFast {
		ctx, stop = context.WithCancelCause(ctx)
		defer stop(nil)
	}
	ready := make(map[string]chan struct{})
	done := make(map[string]chan struct{})
	var order []task.Task
	producers := make(map[string]task.Task)
	p.ready = ready
	for _, t := range catalog {
		if !selected[t.Name] {
			continue
		}
		producers[t.Name] = t
		if len(t.Early) > 0 {
			p.early[t.Name] = &opening{opened: make(chan struct{})}
		}
		for _, need := range t.Needs {
			if done[need] == nil {
				return fmt.Errorf("%s needs %s, which the catalog lists after it", t.Name, need)
			}
		}
		done[t.Name] = make(chan struct{})
		ready[t.Name] = done[t.Name]
		if p.Publish && !p.awaited(t) {
			ready[t.Name] = make(chan struct{})
		}
		p.pipeline(t, producers)
		p.order = append(p.order, t.Name)
		order = append(order, t)
	}
	if p.host == role.MacOS && !p.declaredKeys() {
		p.testable = map[string]bool{}
		for _, consumer := range order {
			if consumer.TestableImports == nil {
				continue
			}
			names, err := consumer.TestableImports(p.Workspace)
			if err != nil {
				return fmt.Errorf("check testable imports of %s: %w", consumer.Name, err)
			}
			for _, name := range names {
				p.testable[name] = true
			}
		}
	}
	if p.Await > 0 {
		// A local leaf can start a long chain in another hosted job.
		// Include the other runners' consumers when ranking producers.
		p.priority = downstreamDepth(catalog, true)
		// One tier above every local chain, preserving depth within each tier.
		for _, name := range p.Shared {
			p.priority[name] += len(catalog)
		}
	} else {
		p.priority = downstreamDepth(order, false)
		if p.FailFast {
			// A ready test can already answer while deeper builds continue.
			for _, t := range order {
				if strings.HasPrefix(t.Name, "test.") {
					p.priority[t.Name] += len(order)
				}
			}
		}
	}
	// A hosted job names only unresolved tasks. Stage their direct tree
	// inputs as each becomes trusted, overlapping other prerequisite waits.
	// A hit behind another hit needs no payload.
	readers := map[string]string{}
	if p.Publish && p.Await > 0 && !p.DryRun {
		for _, t := range order {
			if !p.awaited(t) {
				for _, need := range t.Needs {
					if readers[need] == "" || p.priority[t.Name] > p.priority[readers[need]] {
						readers[need] = t.Name
					}
				}
			}
		}
	}
	var failures []error
	var failuresMu sync.Mutex
	var wait sync.WaitGroup
	for _, t := range order {
		wait.Go(func() {
			defer close(done[t.Name])
			inputs := ready
			if p.awaited(t) {
				// A foreign job cannot see this job's unpublished inputs.
				inputs = done
			}
			waiting := p.begin(t.Name, trace.SpanPrerequisites, trace.Event{})
			for _, need := range t.Needs {
				if slices.Contains(p.following[t.Name], need) {
					select {
					case <-p.early[need].opened:
					case <-inputs[need]:
					}
					continue
				}
				<-inputs[need]
			}
			waited := waiting.end(ctx, nil, trace.Event{})
			ctx := product.WithPriority(ctx, p.priority[t.Name])
			err := p.resolveReady(ctx, t)
			if err != nil && stop != nil {
				stop(errFirstFailure)
			}
			if ready[t.Name] != done[t.Name] {
				p.mu.Lock()
				result := p.results[t.Name]
				p.mu.Unlock()
				if err == nil && (result.State == StateExecuted || result.State == StateHit) {
					p.trace().Emit(trace.Event{Kind: trace.KindReady, Task: t.Name})
					close(ready[t.Name])
					if err = p.commit(ctx, t, result, done); err != nil {
						err = p.fail(ctx, t, result, err)
					}
				} else {
					defer close(ready[t.Name])
				}
			}
			p.settle(recordContext, t, waited)
			if reader := readers[t.Name]; reader != "" && p.awaited(t) && err == nil {
				p.mu.Lock()
				_, tree := p.remote[t.Name].Outputs["tree"]
				p.mu.Unlock()
				if tree {
					// Release the dependency immediately. A demand fetch joins
					// this transfer under fetchFor's lock or retries a failed
					// speculation. Only a required read can fail the build.
					wait.Go(func() {
						priority := max(p.priority[reader], p.priority[t.Name])
						_, _ = p.fetchFor(product.WithPriority(ctx, priority), reader, t.Name, "tree")
					})
				}
			}
			if err != nil {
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

// downstreamDepth counts remaining edges, a cost-independent estimate
// available on a cold build. This only controls admission of ready work.
// Neither keys nor the order in which prerequisites settle depend on it.
func downstreamDepth(order []task.Task, hosted bool) map[string]int {
	depth := make(map[string]int, len(order))
	for _, t := range slices.Backward(order) {
		if hosted && t.Hardware != "" {
			continue
		}
		for _, need := range t.Needs {
			depth[need] = max(depth[need], depth[t.Name]+1)
		}
	}
	return depth
}

// timed is a span of a task's resolution, traced and clocked.
type timed struct {
	span    *trace.Span
	started time.Time
}

// begin opens a span of task's resolution.
func (p *planner) begin(task, name string, detail trace.Event) timed {
	return timed{span: p.trace().Begin(task, name, detail), started: time.Now()}
}

// end closes the span with result and returns how long it lasted. A span
// that ends in err failed, or was cancelled when the run was interrupted,
// unless result already says how it ended.
func (span timed) end(ctx context.Context, err error, result trace.Event) float64 {
	if err != nil && result.Outcome == "" {
		if ctx.Err() != nil {
			result.Outcome = "cancelled"
		} else {
			result.Outcome, result.Error = "failed", err.Error()
		}
	}
	span.span.End(result)
	return time.Since(span.started).Seconds()
}

// settle records a task's final result: in the run's trace and its results,
// and, for a task whose key the run accepted, as the identity the checkout
// remembers, which the next miss is explained against.
func (p *planner) settle(ctx context.Context, t task.Task, waited float64) {
	p.mu.Lock()
	result := p.results[t.Name]
	if result == nil {
		p.mu.Unlock()
		return
	}
	result.Timing.PrerequisiteSeconds = waited
	settled := *result
	settled.Outputs = maps.Clone(result.Outputs)
	results := p.record
	p.mu.Unlock()
	state := settled.State
	if state == StateFailed && p.interrupted(ctx) {
		// An interrupted run stopped the task; it did not fail it.
		state = "cancelled"
	}
	p.trace().Emit(trace.Event{Kind: trace.KindTask, Task: t.Name, Result: &trace.Task{
		Key: settled.Key, Role: t.Role, Group: t.Group, Configuration: t.Configuration, Target: t.Target,
		State: state, Miss: settled.Miss, Cause: settled.Cause, Local: settled.Local, Awaited: settled.Awaited,
		Needs: t.Needs, Early: p.following[t.Name], Reads: settled.Reads, Outputs: settled.Outputs, Error: settled.Error,
	}})
	if err := results.add(settled); err != nil {
		fmt.Fprintf(p.Log, "%s: record the result: %v\n", t.Name, err)
	}
	if p.DryRun || settled.Key == "" {
		return
	}
	switch settled.State {
	case StateHit, StateCached, StateHanded, StateExecuted, StateReproduced:
		record := explain.Record{Task: t.Name, Key: settled.Key, Inputs: settled.Inputs, Reads: settled.Reads}
		if err := explain.Remember(p.Workspace, record); err != nil {
			fmt.Fprintf(p.Log, "%s: remember its identity: %v\n", t.Name, err)
		}
	}
}

// resultStream appends each settled result to the run's directory as it
// settles, one JSON result a line, compressed, so an interrupted run keeps
// the identities it resolved.
type resultStream struct {
	mu      sync.Mutex
	file    *os.File
	zip     *gzip.Writer
	encoder *json.Encoder
}

func newResultStream(directory string) (*resultStream, error) {
	file, err := os.OpenFile(filepath.Join(directory, explain.ResultsFile), os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0600)
	if err != nil {
		return nil, err
	}
	zip := gzip.NewWriter(file)
	return &resultStream{file: file, zip: zip, encoder: json.NewEncoder(zip)}, nil
}

func (stream *resultStream) add(result Result) error {
	if stream == nil {
		return nil
	}
	stream.mu.Lock()
	defer stream.mu.Unlock()
	if stream.file == nil {
		return nil
	}
	return errors.Join(stream.encoder.Encode(result), stream.zip.Flush())
}

func (stream *resultStream) close() error {
	if stream == nil {
		return nil
	}
	stream.mu.Lock()
	defer stream.mu.Unlock()
	if stream.file == nil {
		return nil
	}
	err := errors.Join(stream.zip.Close(), stream.file.Close())
	stream.file = nil
	return err
}

// resolveReady resolves a task once its inputs are available.
func (p *planner) resolveReady(ctx context.Context, t task.Task) error {
	var blocked, waiting []string
	p.mu.Lock()
	for _, need := range t.Needs {
		if slices.Contains(p.following[t.Name], need) && !p.hasEnded(need) {
			// Its state is its own until it ends; confirm reads it then.
			continue
		}
		switch p.results[need].State {
		case StateFailed, StateBlocked:
			// A task that only failed to reproduce still has its product.
			if len(p.results[need].Diverged) == 0 {
				blocked = append(blocked, need)
			}
		case StatePending, StateWaiting:
			waiting = append(waiting, need)
		}
	}
	switch {
	case len(blocked) > 0:
		p.results[t.Name] = &Result{Task: t.Name, Role: t.Role, State: StateBlocked, Blocked: blocked}
	case errors.Is(context.Cause(ctx), errFirstFailure):
		p.results[t.Name] = &Result{Task: t.Name, Role: t.Role, State: StateUnstarted}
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
	if err == nil && t.Verify != nil {
		switch result.State {
		case StateHit, StateCached, StateHanded, StateExecuted, StateReproduced:
			err = t.Verify(result.Outputs, func(slot string) (string, error) {
				return p.fetch(ctx, t.Name, slot)
			})
			if err == nil {
				// A reused product is whole at once.
				p.release(t.Name)
			}
		}
	}
	failed, unconfirmed := p.confirm(ctx, t)
	if err == nil {
		err = unconfirmed
	}
	if len(failed) > 0 {
		// Whatever the task made or met of a failed task's early outputs, it
		// is blocked, as it is when that task fails before handing any on.
		p.mu.Lock()
		if result == nil {
			result = &Result{Task: t.Name, Role: t.Role}
			p.results[t.Name] = result
		}
		result.State, result.Blocked = StateBlocked, failed
		p.mu.Unlock()
		return nil
	}
	if err != nil {
		return p.fail(ctx, t, result, err)
	}
	return nil
}

func (p *planner) fail(ctx context.Context, t task.Task, result *Result, err error) error {
	p.mu.Lock()
	if result == nil {
		result = &Result{Task: t.Name, Role: t.Role}
		p.results[t.Name] = result
	}
	result.State, result.Error = StateFailed, err.Error()
	if errors.Is(context.Cause(ctx), errFirstFailure) && errors.Is(err, context.Canceled) {
		result.State, result.Error = StateCancelled, errFirstFailure.Error()
	}
	p.mu.Unlock()
	// Never hold the planner lock across an artifact or registry write.
	if result.Key == "" || result.Local || p.awaited(t) || ctx.Err() != nil {
		return err
	}
	var markErr error
	switch {
	case p.Run != nil && slices.Contains(p.Shared, t.Name):
		reason := filepath.Join(p.kept, t.Name+".failure")
		if markErr = os.WriteFile(reason, []byte(t.Name+": "+err.Error()), 0644); markErr == nil {
			markErr = p.Run.Put(ctx, p.failureName(result.Key), reason)
		}
	case p.Publish && p.Attempt != "":
		markErr = product.MarkFailed(ctx, p.publisher.target, p.Attempt, result.Key, t.Name+": "+err.Error())
	}
	if markErr != nil {
		return errors.Join(err, fmt.Errorf("record the failure for awaiting jobs: %w", markErr))
	}
	return err
}

// ciProducing returns how long to wait for a missing product that the
// protected CI run of the checkout's revision is still producing, and tells
// the developer once when the run is not set to wait.
func (p *planner) ciProducing(ctx context.Context, t task.Task) (time.Duration, bool) {
	if p.producing == nil || p.Publish || p.Reproduce || p.Run != nil {
		return 0, false
	}
	p.once.Do(func() {
		p.ci, p.building = p.producing(ctx)
		if p.building && p.WaitForCI == 0 {
			fmt.Fprintf(p.Log, "CI run %d is still producing this revision's products (%s); "+
				"--wait-for-ci 30m fetches them when it publishes instead of building them here\n", p.ci.ID, p.ci.URL)
		}
	})
	if !p.building || p.WaitForCI == 0 {
		return 0, false
	}
	return p.WaitForCI, true
}

// awaited reports whether another job produces a task this run needs: one
// it does not name, or names for another role.
func (p *planner) awaited(t task.Task) bool {
	return p.Await > 0 && (!p.named[t.Name] || !p.runsHere(t.Role))
}

// repeats reports whether this resolution executes t again to compare it
// with its stored product. A reproduction repeats what this host owns and
// does not await, short of measurements, whose outputs follow no key.
func (p *planner) repeats(t task.Task) bool {
	return p.Reproduce && p.runsHere(t.Role) && !p.awaited(t) && !t.Measures
}

// runsHere reports whether this host executes a miss of a task of role: its
// own role's, or a portable task's, which needs no role's tools.
func (p *planner) runsHere(role string) bool { return role == "" || role == p.host }

// wait awaits key's product as t's work: a span of the task's, which fails
// unless the product arrived or the run's handoff came to hold it. A signal
// cancels the run and not the command's own context, so it ends with either.
func (p *planner) wait(ctx context.Context, t task.Task, key string, limit time.Duration, watch bool, timing *Timing) (product.VerifiedProduct, error) {
	ctx, stop := context.WithCancel(ctx)
	defer stop()
	p.mu.Lock()
	session := p.session
	p.mu.Unlock()
	if session != nil {
		defer context.AfterFunc(session.Context(), stop)()
	}
	awaiting := p.begin(t.Name, trace.SpanAwait, trace.Event{})
	p.activity.change(0, 1)
	counted, requests := product.MeasureRequests(ctx)
	verified, polls, err := p.await(counted, t, key, limit, watch)
	p.activity.change(0, -1)
	var failure error
	if _, handed := p.handoffResult(key); err != nil && !handed {
		failure = err
	}
	costs := requestCosts(requests)
	if costs.Retries == nil {
		costs.Retries = map[string]int{}
	}
	costs.Retries["polls"] = polls
	timing.AwaitSeconds = awaiting.end(ctx, failure, costs)
	return verified, err
}

// await looks a key up until its product appears, for at most Await.
// When watch is set, the protected CI run producing this revision must still
// be running.
func (p *planner) await(ctx context.Context, t task.Task, key string, limit time.Duration, watch bool) (product.VerifiedProduct, int, error) {
	polls := 0
	verified, err := p.pollProduct(ctx, t, key, limit, watch, &polls)
	return verified, polls, err
}

// pollProduct is await, counting its lookups in polls.
func (p *planner) pollProduct(ctx context.Context, t task.Task, key string, limit time.Duration, watch bool, polls *int) (product.VerifiedProduct, error) {
	deadline := time.Now().Add(limit)
	fmt.Fprintf(p.Log, "%-30s %s  awaiting its product\n", t.Name, key[:12])
	interval := min(p.poll, 5*time.Second)
	proof := false
	for {
		if err := ctx.Err(); err != nil {
			return product.VerifiedProduct{}, err
		}
		final := !time.Now().Before(deadline)
		// Ask before the lookup: what a job published before it ended is
		// then found.
		producer, conclusion := p.producerEnded(ctx, t.Name)
		*polls++
		verified, err := p.lookup(ctx, key)
		if err == nil || !(errors.Is(err, product.ErrMissing) || errors.Is(err, product.ErrUnproven)) {
			return verified, err
		}
		if p.Run != nil {
			found, reason, sharedErr := p.shared(ctx, key)
			if found && sharedErr == nil {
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
		if watch {
			p.mu.Lock()
			run := p.ci
			p.mu.Unlock()
			if refreshed, refreshErr := cirun.Refresh(ctx, http.DefaultClient, run); refreshErr == nil && !refreshed.Active() {
				// It may have published on its way out.
				*polls++
				if verified, err = p.lookup(ctx, key); err == nil || (!errors.Is(err, product.ErrMissing) && !errors.Is(err, product.ErrUnproven)) {
					return verified, err
				}
				return verified, fmt.Errorf("CI run %d finished without publishing product %s: %s", run.ID, key, run.URL)
			}
		}
		if conclusion != "" {
			return verified, fmt.Errorf("job %s ended (%s) without publishing product %s (%v)", producer, conclusion, key, err)
		}
		if final {
			return verified, fmt.Errorf("no job published product %s within %s (%v)", key, limit, err)
		}
		// Seeing the manifest is progress. Its proof usually follows
		// shortly. Reset once so a delayed signer cannot cause a spin.
		if !proof && errors.Is(err, product.ErrUnproven) {
			proof = true
			interval = min(p.poll, time.Second)
		}
		// Spread lookups around the steady interval. Always check the
		// product again at the deadline, including for short waits.
		delay := interval - interval/5 + rand.N(max(time.Nanosecond, 2*interval/5))
		interval = min(p.poll, interval*2)
		select {
		case <-time.After(min(delay, time.Until(deadline))):
		case <-ctx.Done():
			return verified, ctx.Err()
		}
	}
}

// endedInterval spaces the questions about the attempt's jobs: every waiting
// job of every run asks the service within one hourly allowance.
const endedInterval = 2 * time.Minute

// producerEnded names the attempt's job that produces a task, with its
// conclusion once it ended and none before. A question the service does not
// answer leaves the wait to its limit.
func (p *planner) producerEnded(ctx context.Context, name string) (job, conclusion string) {
	job = p.Producers[name]
	if job == "" || p.Ended == nil {
		return job, ""
	}
	p.endedMu.Lock()
	defer p.endedMu.Unlock()
	if p.endedAt.IsZero() || time.Since(p.endedAt) >= endedInterval {
		ended, err := p.Ended(ctx)
		p.endedAt = time.Now()
		if err == nil {
			p.ended = ended
		} else if ctx.Err() == nil {
			fmt.Fprintf(p.Log, "cannot tell which jobs of the run have ended: %v\n", err)
		}
	}
	return job, p.ended[job]
}

// inputs completes a task's own inputs with its recipe identity and the
// declarations of every tool it reads.
func (p *planner) inputs(ctx context.Context, t task.Task, env *task.Env) (identity.Inputs, error) {
	var inputs identity.Inputs
	if t.Inputs != nil {
		var err error
		if inputs, err = t.Inputs(ctx, env); err != nil {
			return inputs, err
		}
	}
	recipe, err := p.recipeSources(ctx, t.Recipe, t.Role)
	if err != nil {
		return inputs, err
	}
	baseline := p.env.Baseline
	tools := map[string]string{"go": baseline.Go}
	switch t.Role {
	case role.Linux:
		// A Linux task reads its environment's trees, which it consumes
		// by digest, and no system: the tools it names are host packages.
	case role.MacOS:
		tools["system"] = baseline.MacOS.System
	case role.Windows:
		tools["system"] = baseline.Windows.System
	case "":
		// A portable task reads no system. One that runs the Swift
		// toolchain names both hosts' in its inputs (internal/hostswift).
		if len(t.Tools) > 0 {
			return inputs, fmt.Errorf("a task without a role reads no tools, but declares %v", t.Tools)
		}
	default:
		return inputs, fmt.Errorf("unsupported role %q", t.Role)
	}
	for _, name := range t.Tools {
		switch {
		case t.Role == role.MacOS && (name == "swift" || name == "xcode"):
			tools[name] = baseline.MacOS.Xcode
		case t.Role == role.Linux:
			tools[name], err = baseline.Package(name)
		case t.Role == role.Windows:
			tools[name], err = baseline.Tool(name)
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

// recipeSources reads a recipe's sources once for each role of the
// resolution: every task of a recipe on a role is keyed by the same code, the
// code this command was built from, as Go builds it for the role's system. A
// task without a role runs on any host, so all of the recipe's files key it.
func (p *planner) recipeSources(ctx context.Context, recipe, owner string) ([]identity.Source, error) {
	of := recipeOf{recipe, owner}
	p.mu.Lock()
	read := p.recipes[of]
	if read == nil {
		if p.recipes == nil {
			p.recipes = map[recipeOf]*recipeRead{}
		}
		read = new(recipeRead)
		p.recipes[of] = read
	}
	p.mu.Unlock()
	read.once.Do(func() {
		read.sources, read.err = identity.RecipeSources(ctx, p.Workspace, recipe, systems[owner])
	})
	return slices.Clone(read.sources), read.err
}

// systems are what the roles' tasks run on.
var systems = map[string]identity.System{
	role.Linux:   {OS: "linux", Arch: "amd64"},
	role.MacOS:   {OS: "darwin", Arch: "arm64"},
	role.Windows: {OS: "windows", Arch: "amd64"},
}

type recipeOf struct{ recipe, role string }

type recipeRead struct {
	once    sync.Once
	sources []identity.Source
	err     error
}

// execute runs actions as the work of the task owner.
func (p *planner) execute(ctx context.Context, owner string, actions []task.Action) error {
	// A measurement, and a lane on the machine's own display, runs alone:
	// no compile, link, test or measurement of any command executes beside
	// it.
	alone := p.tasks[owner].Measures || p.tasks[owner].Alone
	converted := make([]execution.Action, 0, len(actions))
	for _, action := range actions {
		converted = append(converted, execution.Action{
			FailFast: p.FailFast,
			Task:     graph.Task{Name: action.Name, Dependencies: action.After, Exclusive: action.Exclusive},
			Alone:    alone,
			Priority: p.priority[owner],
			Class:    action.Class,
			Command:  action.Command,
			Func:     action.Func,
		})
	}
	session, err := p.open(ctx)
	if err != nil {
		return err
	}
	return session.Run(ctx, owner, converted)
}

// open returns the command's run, which the first call starts with its
// record; it takes the checkout only once something executes.
func (p *planner) open(ctx context.Context) (*execution.Session, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.session == nil {
		session, err := execution.Open(ctx, p.Workspace, p.report, p.header(ctx))
		if err != nil {
			return nil, err
		}
		if p.record, err = newResultStream(session.Dir()); err != nil {
			return nil, errors.Join(err, session.Close())
		}
		p.session = session
	}
	return p.session, nil
}

// awaitMachine returns once no run holds the machine alone or waits to: it
// passes the machine's gate, which such a run keeps closed, and lets go.
func (p *planner) awaitMachine(ctx context.Context) error {
	machine, err := hold.Account()
	if err != nil {
		return err
	}
	busy := func(holders []hold.Holder) {
		fmt.Fprintf(p.Log, "planning is %s\n", hold.Waiting(hold.Machine, holders))
	}
	release, err := machine.Take(ctx, hold.Request{Resource: hold.Machine, Shared: true, Checkout: p.Workspace, Work: "planning"}, busy)
	if err != nil {
		return err
	}
	release()
	return nil
}

// hold takes the resource t holds, alone, for its run.
func (p *planner) hold(ctx context.Context, t task.Task, key string) (func(), error) {
	machine, err := hold.Account()
	if err != nil {
		return nil, err
	}
	return machine.Take(ctx, hold.Request{Resource: t.Holds, Checkout: p.Workspace, Work: t.Name}, func(holders []hold.Holder) {
		fmt.Fprintf(p.Log, "%-30s %s  %s\n", t.Name, key[:12], hold.Waiting(t.Holds, holders))
	})
}

// admit admits the command to the checkout, whose task directories are then
// the command's alone: the checkout admits one executing command at a time.
// It empties them of what a killed command left before its own first task
// executes.
func (p *planner) admit(ctx context.Context) error {
	session, err := p.open(ctx)
	if err != nil {
		return err
	}
	if err := session.Admit(ctx); err != nil {
		return err
	}
	p.admission.Lock()
	defer p.admission.Unlock()
	if p.admitted {
		return nil
	}
	if err := os.RemoveAll(layout.WorkRoot(p.Workspace)); err != nil {
		return err
	}
	p.admitted = true
	return nil
}

// vacate removes the directories the command's tasks executed in. The
// command does so before its execution closes, while it holds the checkout.
// Until then a finished task's directory holds its staged imports, and a
// failed one's everything.
func (p *planner) vacate() error {
	p.admission.Lock()
	defer p.admission.Unlock()
	if !p.admitted {
		return nil
	}
	p.admitted = false
	return os.RemoveAll(layout.WorkRoot(p.Workspace))
}

// observed reads this host's tool facts for t, as a span of its resolution.
func (p *planner) observed(ctx context.Context, t task.Task, declared map[string]string, timing *Timing) (map[string]string, []string, error) {
	observing := p.begin(t.Name, trace.SpanHost, trace.Event{})
	observed, differences, err := p.observe(ctx, t, declared)
	timing.HostSeconds += observing.end(ctx, err, trace.Event{})
	return observed, differences, err
}

// lookupOutcome is how a lookup on the product store ended, for the trace.
func lookupOutcome(err error) string {
	switch {
	case err == nil:
		return ""
	case errors.Is(err, product.ErrMissing):
		return "missing"
	case errors.Is(err, product.ErrUnproven):
		return "unproven"
	}
	return "unavailable"
}

// find looks key up on the product store as t's work: a span for resolving
// its tag and, when the store names a manifest, one for verifying it.
func (p *planner) find(ctx context.Context, t task.Task, key string, timing *Timing) (product.VerifiedProduct, error) {
	recorder := p.trace()
	began := recorder.Now()
	resolving := p.begin(t.Name, trace.SpanRemoteLookup, trace.Event{})
	counted, tag, proof := product.MeasureLookup(ctx)
	verified, err := p.lookup(counted, key)
	costs := requestCosts(tag)
	if verified.Verified == 0 {
		costs.Outcome = lookupOutcome(err)
		timing.LookupSeconds += resolving.end(ctx, nil, costs)
		return verified, err
	}
	resolved := began + int64(verified.Resolved)
	resolving.span.EndAt(resolved, costs)
	costs = requestCosts(proof)
	costs.Outcome = lookupOutcome(err)
	recorder.Complete(t.Name, trace.SpanVerify, resolved, resolved+int64(verified.Verified), costs)
	timing.LookupSeconds += verified.Resolved.Seconds()
	timing.VerifySeconds += verified.Verified.Seconds()
	return verified, err
}

func (p *planner) resolve(ctx context.Context, t task.Task) (*Result, error) {
	var reads []trace.Read
	env := p.environment(t.Name, &reads)
	deriving := p.begin(t.Name, trace.SpanIdentity, trace.Event{})
	inputs, err := p.inputs(ctx, t, env)
	if err != nil {
		deriving.end(ctx, err, trace.Event{})
		return nil, fmt.Errorf("derive inputs: %w", err)
	}
	key, encoded, err := inputs.Key()
	derived := deriving.end(ctx, err, trace.Event{})
	if err != nil {
		return nil, err
	}
	p.mu.Lock()
	consumed := slices.Clone(reads)
	p.mu.Unlock()
	result := &Result{
		Task: t.Name, Role: t.Role, Key: key, Outputs: make(map[string]string), Inputs: encoded, Reads: consumed,
		Awaited: p.awaited(t), Timing: Timing{IdentitySeconds: derived},
	}
	p.mu.Lock()
	p.results[t.Name] = result
	p.mu.Unlock()
	if want, ok := p.Expect[t.Name]; ok && want != key {
		return result, fmt.Errorf("this %s host derives key %s, where the run's planning job derived %s: "+
			"the roles disagree on the task's inputs; compare collider plan --json on both", p.host, key, want)
	}

	// A task this host executes under toolchains that differ from the
	// declared ones is keyed by this host's from the start: a product built
	// with the declared toolchains is not its result, and its consumers
	// compiled here could not load it. A CI job holds the planning job's
	// keys instead: it installs the declared toolchains before it executes
	// anything, and plans before installing them.
	if p.runsHere(t.Role) && !p.awaited(t) && !p.declaredKeys() {
		observed, differences, err := p.observed(ctx, t, inputs.Tools, &result.Timing)
		if err != nil {
			return result, err
		}
		if len(differences) > 0 {
			if t.Apple != nil && t.Role == role.MacOS && !p.testable[t.Apple.Module] && newerXcode(inputs.Tools["xcode"], observed["xcode"]) {
				used, err := p.appleFramework(ctx, t, env, result, observed)
				if err != nil || used {
					return result, err
				}
			}
			if p.FetchOnly {
				return result, fmt.Errorf("%s runs under this host's toolchains, which differ from collider/roles.json, and this run is fetch-only:\n  %s", t.Name, strings.Join(differences, "\n  "))
			}
			inputs.Tools = observed
			if key, encoded, err = inputs.Key(); err != nil {
				return result, err
			}
			result.Key, result.Local, result.Differences, result.Inputs = key, true, differences, encoded
			return p.produce(ctx, t, env, inputs, result, nil)
		}
		// Protected CI never builds the debug configuration. A local debug
		// action still checks its host and resolves every published input.
		if t.Configuration == "debug" && !p.FetchOnly && p.Run == nil && p.Job == "" && p.Await == 0 && p.WaitForCI == 0 {
			return p.produce(ctx, t, env, inputs, result, nil)
		}
	}

	verified, err := p.find(ctx, t, key, &result.Timing)
	missing := errors.Is(err, product.ErrMissing) || errors.Is(err, product.ErrUnproven)
	if missing {
		if _, handed := p.handoffResult(key); !handed {
			limit, watch := p.Await, false
			if !p.awaited(t) {
				limit, watch = p.ciProducing(ctx, t)
			}
			if limit > 0 && !p.DryRun {
				verified, err = p.wait(ctx, t, key, limit, watch, &result.Timing)
			}
		}
	}
	var stored *product.VerifiedProduct
	switch {
	case err == nil:
		for slot, output := range verified.Outputs {
			result.Outputs[slot] = output.Digest.String()
		}
		result.Subject = verified.Manifest.Digest.String()
		if p.repeats(t) {
			// Its own execution names what it produced.
			stored, result.Outputs = &verified, make(map[string]string)
		}
	case errors.Is(err, product.ErrMissing):
		result.Miss = "missing"
	case errors.Is(err, product.ErrUnproven):
		result.Miss = "unproven"
	default:
		result.Cause = CauseUnavailable
		return result, fmt.Errorf("look up %s: %w", key, err)
	}
	handed, shared := p.handoffResult(key)
	switch p.decide(situation{stored: err == nil, handed: shared, elsewhere: !p.runsHere(t.Role) || p.awaited(t), repeats: p.repeats(t)}) {
	case useStored:
		result.State = StateHit
		p.mu.Lock()
		p.remote[t.Name] = verified
		p.mu.Unlock()
		p.log(result)
		return result, nil
	case useHanded:
		for slot, descriptor := range handed.Outputs {
			result.Outputs[slot] = descriptor.Digest.String()
		}
		result.State = StateHanded
		p.mu.Lock()
		p.handed[t.Name] = handed
		p.mu.Unlock()
		p.log(result)
		return result, nil
	case reportElsewhere:
		result.State = StatePending
		p.explainMiss(result, product.Absent, false)
		result.Miss += " here; " + t.Role + " produces it"
		p.log(result)
		return result, nil
	case refuseUncompared:
		return result, fmt.Errorf("product %s is %s; reproduction compares against stored products", key, result.Miss)
	case refuseFetchOnly:
		return result, fmt.Errorf("product %s is %s; this run is fetch-only", key, result.Miss)
	case refuseElsewhere:
		if t.Role == p.host {
			return result, fmt.Errorf("product %s is %s; another job produces it", key, result.Miss)
		}
		return result, fmt.Errorf("product %s is %s; its producer runs on %s", key, result.Miss, t.Role)
	}
	_, differences, err := p.observed(ctx, t, inputs.Tools, &result.Timing)
	if err != nil {
		return result, err
	}
	// What reaches here unpublished with a differing host is a CI job
	// planning before it installs the declared toolchains: it reports what
	// it would execute. Only publishing and reproducing need them now.
	if len(differences) > 0 && (p.Publish || p.Reproduce) {
		return result, fmt.Errorf("this host differs from collider/roles.json, so its results cannot be published or compared:\n  %s", strings.Join(differences, "\n  "))
	}
	return p.produce(ctx, t, env, inputs, result, stored)
}

// explainMiss records why a task that executes, or would, reuses nothing,
// and, when its key differs from the identity this checkout last accepted,
// the first inputs that changed.
func (p *planner) explainMiss(result *Result, local product.Presence, reproducing bool) {
	previous, remembered := explain.Recall(p.Workspace, result.Task)
	switch {
	case reproducing:
		result.Cause = CauseReproducing
	case local == product.Evicted:
		result.Cause = CauseEvicted
	case result.Miss == "unproven":
		result.Cause = CauseUntrusted
	case remembered && previous.Key != result.Key:
		result.Cause = CauseChanged
		const shown = 6
		changes := explain.First(previous, explain.Record{Task: result.Task, Key: result.Key, Inputs: result.Inputs, Reads: result.Reads})
		for i, change := range changes {
			if i == shown {
				result.Changed = append(result.Changed, fmt.Sprintf("and %d more", len(changes)-shown))
				break
			}
			result.Changed = append(result.Changed, change.Describe())
		}
	case remembered:
		// The checkout accepted this key before, and nothing holds it now.
		result.Cause = CauseEvicted
	default:
		result.Cause = CauseAbsent
	}
}

// produce reuses this account's result for a task's key, or executes it.
// stored is the product a reproduction compares against. A reproduction
// that runs beside the job building the product holds none yet: it executes
// and then waits for that job to publish it.
func (p *planner) produce(ctx context.Context, t task.Task, env *task.Env, inputs identity.Inputs, result *Result, stored *product.VerifiedProduct) (*Result, error) {
	key := result.Key
	repeating := p.repeats(t)
	presence := product.Absent
	if !p.Publish && !repeating {
		looking := p.begin(t.Name, trace.SpanLocalLookup, trace.Event{})
		saved, found, err := product.LoadLocal(ctx, key)
		outcome := ""
		if found != product.Present {
			outcome = "missing"
		}
		result.Timing.LocalLookupSeconds = looking.end(ctx, err, trace.Event{Outcome: outcome})
		if err != nil {
			return result, err
		}
		presence = found
		if found == product.Present {
			for slot, descriptor := range saved.Outputs {
				result.Outputs[slot] = descriptor.Digest.String()
			}
			result.State = StateCached
			// The resolution holds what it reuses until it closes: a consumer
			// stages a payload long after this decision.
			p.mu.Lock()
			p.cached[t.Name] = saved
			p.mu.Unlock()
			p.log(result)
			return result, nil
		}
	}
	p.explainMiss(result, presence, repeating)
	if p.DryRun {
		result.State = StatePending
		p.log(result)
		return result, nil
	}
	reason := result.Cause
	if result.Local {
		reason += ", this host's toolchains"
	}
	// A role's actions start in roots on Linux, under profiles on macOS and in
	// containers on Windows, which the host must be able to make: a host that
	// cannot is told what it lacks before the first action fails on it.
	if t.Role == p.host && p.sandboxed != nil {
		if err := p.sandboxed(ctx); err != nil {
			return result, err
		}
	}
	// A task executes in its own directory of the checkout, so the command
	// takes the checkout before the task's first step, whether or not that
	// step is an action.
	if t.Holds != "" {
		// The checkout comes before the resource: a run that held the
		// resource while it waited for the checkout would deadlock with the
		// checkout's command waiting for the resource.
		holding := p.begin(t.Name, trace.SpanHold, trace.Event{})
		err := p.admit(ctx)
		var release func()
		if err == nil {
			release, err = p.hold(ctx, t, key)
		}
		result.Timing.HoldSeconds = holding.end(ctx, err, trace.Event{})
		if err != nil {
			return result, err
		}
		defer release()
	} else if err := p.admit(ctx); err != nil {
		return result, err
	}
	// Nothing of an earlier execution stays to be read by this one: a
	// rejected reload executes its task a second time in one command.
	directory := layout.Work(p.Workspace, t.Name)
	if err := os.RemoveAll(directory); err != nil {
		return result, err
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return result, err
	}
	if p.report.Actions {
		fmt.Fprintf(p.Log, "%-30s %s  executing (%s)\n", t.Name, key[:12], reason)
		for _, change := range result.Changed {
			fmt.Fprintf(p.Log, "%-30s   %s\n", "", change)
		}
	}
	// A signal cancels the run, which ends its actions. What the recipe
	// does itself between them, such as a download, ends with them.
	session, err := p.open(ctx)
	if err != nil {
		return result, err
	}
	running, stop := p.watch(ctx, t)
	defer stop()
	defer context.AfterFunc(session.Context(), stop)()
	env.Offer = p.offer(t, directory, stored)
	p.activity.change(1, 0)
	executing := p.begin(t.Name, trace.SpanExecute, trace.Event{Executing: p.activity.running()})
	outputs, err := t.Run(running, env, directory)
	result.Timing.ExecuteSeconds = executing.end(running, err, trace.Event{})
	p.activity.change(-1, 0)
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
	// Nothing made of an early output is kept before its producer ends well.
	if failed, err := p.confirm(ctx, t); err != nil {
		return result, err
	} else if len(failed) > 0 {
		return result, errUnconfirmed
	}
	if repeating && stored == nil {
		published, err := p.wait(running, t, key, p.Await, false, &result.Timing)
		if err != nil {
			return result, fmt.Errorf("look up %s: %w", key, err)
		}
		result.Subject, result.Miss = published.Manifest.Digest.String(), ""
		stored = &published
	}
	storing := p.begin(t.Name, trace.SpanStore, trace.Event{})
	var size int64
	p.mu.Lock()
	offered := p.offered[t.Name]
	p.mu.Unlock()
	for slot, path := range outputs {
		sum, err := fileDigest(path)
		if err == nil && offered[slot] != "" && offered[slot] != sum.String() {
			err = fmt.Errorf("handed on %s as %s and then returned %s", slot, offered[slot], sum)
		}
		if err != nil {
			storing.end(ctx, err, trace.Event{})
			return result, err
		}
		if info, err := os.Stat(path); err == nil {
			size += info.Size()
		}
		result.Outputs[slot] = sum.String()
	}
	if stored != nil {
		var diverged []string
		for slot, output := range stored.Outputs {
			if result.Outputs[slot] != output.Digest.String() {
				diverged = append(diverged, slot)
			}
		}
		if len(diverged) > 0 {
			slices.Sort(diverged)
			err := p.diverge(ctx, t, result, *stored, directory, outputs, diverged)
			storing.end(ctx, err, trace.Event{Bytes: size})
			return result, err
		}
	}
	// The directory goes with the command's execution, and the resolution
	// can stay open past that, so what it keeps of the task lives apart.
	for slot, path := range outputs {
		kept := filepath.Join(p.kept, t.Name, slot)
		if offered[slot] != "" {
			// Kept when it was handed on, and a consumer may be reading it.
			outputs[slot] = kept
			continue
		}
		if err := take(directory, path, kept); err != nil {
			err = fmt.Errorf("keep output %s: %w", slot, err)
			storing.end(ctx, err, trace.Event{Bytes: size})
			return result, err
		}
		outputs[slot] = kept
	}
	p.mu.Lock()
	p.local[t.Name] = outputs
	p.mu.Unlock()
	// The task succeeded whether or not its directory empties. What stays
	// goes with the command's execution, which reports what it cannot remove.
	_ = p.staged.reclaim(directory)
	if stored != nil {
		result.Timing.StoreSeconds = storing.end(ctx, nil, trace.Event{Bytes: size})
		if p.Prove {
			if err := p.witness(ctx, t, result, *stored); err != nil {
				return result, err
			}
		}
		result.State = StateReproduced
		p.log(result)
		return result, nil
	}
	result.State = StateExecuted
	_, err = product.SaveLocal(ctx, key, outputs)
	result.Timing.StoreSeconds = storing.end(ctx, err, trace.Event{Bytes: size})
	if err != nil {
		return result, fmt.Errorf("keep the result: %w", err)
	}
	if p.Publish {
		// resolveReady still has to check this task's evidence.
		return result, nil
	}
	if p.Run != nil && !result.Local && slices.Contains(p.Shared, t.Name) {
		sharing := p.begin(t.Name, trace.SpanShare, trace.Event{})
		err := p.share(ctx, t, key, outputs)
		result.Timing.ShareSeconds = sharing.end(ctx, err, trace.Event{Bytes: size})
		if err != nil {
			return result, fmt.Errorf("share with the run: %w", err)
		}
	}
	p.log(result)
	return result, nil
}

func (p *planner) log(result *Result) {
	if !p.report.Actions && !p.DryRun {
		if strings.HasPrefix(result.Task, "test.") {
			fmt.Fprintf(p.Log, "%s %s\n", result.Task, result.State)
		}
		return
	}
	detail := result.State
	if result.Local {
		detail += " under this host's toolchains"
	}
	if result.Miss != "" {
		detail += " after " + result.Miss + " lookup"
	}
	if result.Subject != "" && result.State == StateExecuted {
		detail += ", published " + result.Subject
	}
	fmt.Fprintf(p.Log, "%-30s %s  %s\n", result.Task, result.Key[:12], detail)
}

// digest returns a producer's verified or produced output digest.
func (p *planner) digest(task, slot string) (string, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if sum, ok := p.offered[task][slot]; ok {
		// The producer may still be filling its result.
		return sum, nil
	}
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

// fetch stages a task output for the command itself.
func (p *planner) fetch(ctx context.Context, task, slot string) (string, error) {
	return p.fetchFor(ctx, "", task, slot)
}

// fetchFor returns a local copy of a task output, staging it once, as
// consumer's work.
func (p *planner) fetchFor(ctx context.Context, consumer, task, slot string) (string, error) {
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
	directory := filepath.Join(p.kept, task)
	if isRemote && p.tasks[task].Apple != nil {
		// A rejected reload builds from source and keeps its own outputs.
		directory = filepath.Join(directory, "declared")
	}
	path = filepath.Join(directory, slot)
	stage := func(descriptor oci.Descriptor, materialize func(context.Context) error) (string, error) {
		if err := os.MkdirAll(directory, 0700); err != nil {
			return "", err
		}
		transferring := p.begin(task, trace.SpanTransfer, trace.Event{For: consumer})
		counted, retries := product.MeasureRequests(ctx)
		err := materialize(counted)
		costs := requestCosts(retries)
		costs.Bytes = descriptor.Size
		transferring.end(ctx, err, costs)
		if err != nil {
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
	case isCached && (!isRemote || slot == "module"):
		descriptor, ok := saved.Outputs[slot]
		if !ok {
			return "", fmt.Errorf("%s has no output %q", task, slot)
		}
		return stage(descriptor, func(ctx context.Context) error {
			if err := saved.Materialize(ctx, slot, path); err != nil {
				return fmt.Errorf("stage %s output %s: %w", task, slot, err)
			}
			return nil
		})
	case isHanded:
		descriptor, ok := handed.Outputs[slot]
		if !ok {
			return "", fmt.Errorf("%s has no output %q", task, slot)
		}
		return stage(descriptor, func(ctx context.Context) error {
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
		return stage(descriptor, func(ctx context.Context) error {
			started := time.Now()
			if err := p.materialize(ctx, descriptor, path); err != nil {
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
	packed := filepath.Join(p.kept, t.Name+".handoff.tar")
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
	packed := filepath.Join(p.kept, key+".handoff.tar")
	defer os.Remove(packed)
	found, err := p.Run.Get(ctx, "product-"+key, packed)
	if err != nil || found {
		if found {
			err = p.handoff.Add(key, packed)
		}
		return found, "", err
	}
	reason := filepath.Join(p.kept, key+".failure")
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

func duration(seconds float64) string {
	return time.Duration(seconds * float64(time.Second)).Round(100 * time.Millisecond).String()
}

// activity counts the tasks executing and the tasks awaiting another job's
// product, and accumulates the time in which some task awaited while none
// executed: the job's runner sat idle on other jobs.
type activity struct {
	mu                  sync.Mutex
	executing, awaiting int
	since               time.Time
	waited              time.Duration
}

func (a *activity) change(executing, awaiting int) {
	a.mu.Lock()
	defer a.mu.Unlock()
	now := time.Now()
	if a.executing == 0 && a.awaiting > 0 {
		a.waited += now.Sub(a.since)
	}
	a.executing += executing
	a.awaiting += awaiting
	a.since = now
}

// running is how many tasks are executing now.
func (a *activity) running() int {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.executing
}

func (a *activity) idle() time.Duration {
	a.mu.Lock()
	defer a.mu.Unlock()
	waited := a.waited
	if a.executing == 0 && a.awaiting > 0 {
		waited += time.Since(a.since)
	}
	return waited
}

// producingRevision finds the protected CI run still producing the
// checkout's revision, when the checkout's tracked files are exactly that
// revision; any failure to tell means there is none to wait for.
func producingRevision(ctx context.Context, workspace string) (cirun.Run, bool) {
	git := func(args ...string) (string, error) {
		command := exec.CommandContext(ctx, "git", append([]string{"-C", workspace}, args...)...)
		output, err := command.Output()
		return strings.TrimSpace(string(output)), err
	}
	revision, err := git("rev-parse", "HEAD")
	if err != nil {
		return cirun.Run{}, false
	}
	if _, err := git("diff", "--quiet", "HEAD", "--"); err != nil {
		return cirun.Run{}, false
	}
	run, found, err := cirun.Producing(ctx, http.DefaultClient, revision)
	return run, found && err == nil
}
