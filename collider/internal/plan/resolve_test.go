package plan

import (
	"context"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2/content/memory"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/layout"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// A host that matches the declared roles keeps its unpublished results under
// the declared key; a host that differs keys them by its own toolchains, can
// never publish them, and still reuses them on the next run.
func TestAssignment(t *testing.T) {
	owners := map[string]string{"app": "mac", "package": "mac", "generator": "linux"}
	if err := checkAssignment("mac", owners, map[string]bool{"app": true, "package": true}); err != nil {
		t.Fatal(err)
	}
	for _, roots := range []map[string]bool{
		{"app": true},
		{"app": true, "package": true, "generator": true},
		{"app": true, "package": true, "extra": true},
	} {
		if checkAssignment("mac", owners, roots) == nil {
			t.Errorf("accepted %v", roots)
		}
	}
}

func TestUnpublishedResultsAreKeptUnderTheHostsKey(t *testing.T) {
	root, baseline := planWorkspace(t)
	executions := 0
	recipe := task.Task{
		Name: "recipe", Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
		Outputs: []string{"out"}, Tools: []string{"kitty"},
		Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
			executions++
			output := filepath.Join(directory, "out")
			return map[string]string{"out": output}, os.WriteFile(output, []byte("built"), 0644)
		},
	}
	var differences []string
	resolve := func(options Options) (*Result, error) {
		t.Helper()
		p := testPlanner(t, root, baseline, role.Linux, options)
		p.observe = func(_ context.Context, _ task.Task, declared map[string]string) (map[string]string, []string, error) {
			observed := make(map[string]string)
			for name, value := range declared {
				observed[name] = value
			}
			if differences != nil {
				observed["kitty"] = "kitty=22-1"
			}
			return observed, differences, nil
		}
		return p.resolve(context.Background(), recipe)
	}

	// A product the declared toolchains built is not this host's result:
	// consumers compiled under a differing toolchain could not load it.
	published := func(p *planner) {
		p.lookup = func(_ context.Context, key string) (product.VerifiedProduct, error) {
			return product.VerifiedProduct{Metadata: product.Metadata{TaskKey: key,
				Outputs: map[string]oci.Descriptor{"out": {Digest: digest.FromString("published")}}}}, nil
		}
	}
	withPublished := func(options Options) (*Result, error) {
		t.Helper()
		p := testPlanner(t, root, baseline, role.Linux, options)
		published(p)
		p.observe = func(_ context.Context, _ task.Task, declared map[string]string) (map[string]string, []string, error) {
			observed := map[string]string{}
			for name, value := range declared {
				observed[name] = value
			}
			observed["kitty"] = "kitty=22-1"
			return observed, []string{"kitty: declared kitty=21, this host has kitty=22-1"}, nil
		}
		return p.resolve(context.Background(), recipe)
	}
	if local, err := withPublished(Options{}); err != nil || local.State != StateExecuted || !local.Local || executions != 1 {
		t.Fatalf("a differing host took the declared product: %+v, %v, %d executions", local, err, executions)
	}
	if hit, err := withPublished(HostedPlan()); err != nil || hit.State != StateHit || hit.Local || executions != 1 {
		t.Fatalf("the planning runner scheduled a published product: %+v, %v", hit, err)
	}
	// A CI job carries the planning job's keys and installs the declared
	// toolchains before executing, so it takes the declared product.
	if hit, err := withPublished(Options{DeclaredKeys: true}); err != nil || hit.State != StateHit || hit.Local || executions != 1 {
		t.Fatalf("a CI job planning before its toolchain install: %+v, %v, %d executions", hit, err, executions)
	}
	// Before installing, a CI job reports what it would execute.
	{
		p := testPlanner(t, root, baseline, role.Linux, HostedPlan())
		p.observe = func(_ context.Context, _ task.Task, declared map[string]string) (map[string]string, []string, error) {
			return declared, []string{"swift: declared 6.4.3, this host has none"}, nil
		}
		if pending, err := p.resolve(context.Background(), recipe); err != nil || pending.State != StatePending || pending.Local {
			t.Fatalf("a CI job planning before its toolchain install: %+v, %v", pending, err)
		}
	}
	executions = 0
	if err := os.RemoveAll(os.Getenv("XDG_CACHE_HOME")); err != nil {
		t.Fatal(err)
	}

	declared, err := resolve(Options{})
	if err != nil || declared.State != StateExecuted || declared.Local || executions != 1 {
		t.Fatalf("first run on a declared host: %+v, %v, %d executions", declared, err, executions)
	}
	if again, err := resolve(Options{}); err != nil || again.State != StateCached || again.Key != declared.Key || executions != 1 {
		t.Fatalf("unchanged rerun on a declared host: %+v, %v, %d executions", again, err, executions)
	}

	differences = []string{"kitty: declared kitty=21, this host has kitty=22-1"}
	local, err := resolve(Options{})
	if err != nil || local.State != StateExecuted || !local.Local || local.Key == declared.Key || executions != 2 {
		t.Fatalf("first run on a differing host: %+v, %v, %d executions", local, err, executions)
	}
	if again, err := resolve(Options{}); err != nil || again.State != StateCached || again.Key != local.Key || executions != 2 {
		t.Fatalf("unchanged rerun on a differing host: %+v, %v, %d executions", again, err, executions)
	}
	if _, err := resolve(Options{Publish: true}); err == nil || !strings.Contains(err.Error(), "cannot be published") || executions != 2 {
		t.Fatalf("a differing host published or executed: %v, %d executions", err, executions)
	}
	if _, err := resolve(Options{FetchOnly: true}); err == nil || !strings.Contains(err.Error(), "fetch-only") {
		t.Fatalf("a fetch-only run accepted a local result: %v", err)
	}
}

// A command that decides to reuse a local result still reads it after another
// command reclaims everything idle, and holds nothing of the account cache
// once it has ended.
func TestAReusedLocalResultOutlastsAnotherCommandsPrune(t *testing.T) {
	root, baseline := planWorkspace(t)
	ctx := context.Background()
	stores, err := cache.Account()
	if err != nil {
		t.Fatal(err)
	}
	library := task.Task{
		Name: "library", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) { return identity.Inputs{}, nil },
		Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
			output := filepath.Join(directory, "out")
			return map[string]string{"out": output}, os.WriteFile(output, []byte("library"), 0644)
		},
	}
	var read string
	program := task.Task{
		Name: "program", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Needs: []string{"library"},
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			consumed, err := env.Digest("library", "out")
			return identity.Inputs{Consumed: map[string]string{"library.out": consumed}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			// The other command's prune falls between this command's
			// decision to reuse the library and its first read of it.
			if _, err := cache.Prune(0, stores...); err != nil {
				return nil, err
			}
			library, err := env.Fetch(ctx, "library", "out")
			if err != nil {
				return nil, err
			}
			data, err := os.ReadFile(library)
			read = string(data)
			output := filepath.Join(directory, "out")
			return map[string]string{"out": output}, errors.Join(err, os.WriteFile(output, append(data, " linked"...), 0644))
		},
	}
	first := testPlanner(t, root, baseline, role.Linux, Options{})
	if _, err := recordedRun(t, ctx, first, []task.Task{library}); err != nil {
		t.Fatal(err)
	}
	second := testPlanner(t, root, baseline, role.Linux, Options{})
	if _, err := recordedRun(t, ctx, second, []task.Task{library, program}); err != nil {
		t.Fatalf("a consumer of a reused result, across a prune: %v", err)
	}
	if state := second.results["library"].State; state != StateCached || read != "library" {
		t.Fatalf("the library was %s and read %q", state, read)
	}
	if total, err := cache.Prune(0, stores...); err != nil || total == 0 {
		t.Fatalf("while the command holds the library: %d bytes, %v", total, err)
	}
	if err := (Session{planner: second}).Close(); err != nil {
		t.Fatal(err)
	}
	if total, err := cache.Prune(0, stores...); err != nil || total != 0 {
		t.Fatalf("after the command ended: %d bytes, %v", total, err)
	}
}

// planWorkspace is a checkout with one recipe package, declared roles, and
// a fresh account cache.
func planWorkspace(t *testing.T) (string, role.Baseline) {
	t.Helper()
	cache := t.TempDir()
	t.Setenv("HOME", cache)
	t.Setenv("XDG_CACHE_HOME", cache)
	t.Setenv("LocalAppData", cache)
	root := t.TempDir()
	write := func(path, body string) {
		t.Helper()
		path = filepath.Join(root, path)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	write("collider/roles.json", `{"linux-x86_64":{"packages":{"kitty":"21"}},"macos-arm64":{"system":"macos","xcode":"Xcode 1 (1A)"},
		"windows-x86_64":{"system":"windows-1","swift":{"version":"1","digest":"sha256:a"},"msvc":{"version":"2","digest":"sha256:b"},"windows-sdk":{"version":"3","digest":"sha256:c"}}}`)
	write("collider/go.mod", "module "+identity.Module+"\n\ngo 1.27.0\n\ntoolchain go1.27.5\n")
	write("collider/internal/recipe/recipe.go", "package recipe\n")
	write("collider/internal/layout/layout.go", "package layout\n")
	for _, args := range [][]string{{"init", "-q"}, {"add", "."}} {
		command := exec.Command("git", args...)
		command.Dir = root
		if output, err := command.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, output)
		}
	}
	baseline, err := role.Load(root)
	if err != nil {
		t.Fatal(err)
	}
	return root, baseline
}

// commands holds the planner each test checkout last resolved with. A
// checkout admits one executing command at a time, so a test that resolves
// with several planners runs them as commands in turn: asking for the next
// ends the one before it, as a command's exit does.
var commands sync.Map

func endCommand(p *planner) {
	p.mu.Lock()
	defer p.mu.Unlock()
	_ = p.record.close()
	for _, held := range p.cached {
		held.Release()
	}
	if p.session != nil {
		// A planner the test concluded has closed its own, which wrote this.
		if _, err := os.Stat(filepath.Join(p.session.Dir(), "summary.json")); err != nil {
			_ = p.session.Close()
		}
	}
	p.session = nil
}

// endLast ends the checkout's last command, if any.
func endLast(root string) {
	if last, ok := commands.Load(root); ok {
		endCommand(last.(*planner))
	}
}

func testPlanner(t *testing.T, root string, baseline role.Baseline, host string, options Options) *planner {
	t.Helper()
	options.Workspace, options.Log = root, io.Discard
	endLast(root)
	p := newPlanner(options, host, baseline, t.TempDir())
	commands.Store(root, p)
	t.Cleanup(func() {
		endCommand(p)
		commands.CompareAndDelete(root, p)
	})
	p.lookup = func(context.Context, string) (product.VerifiedProduct, error) {
		return product.VerifiedProduct{}, product.ErrMissing
	}
	p.observe = func(_ context.Context, _ task.Task, declared map[string]string) (map[string]string, []string, error) {
		return declared, nil, nil
	}
	return p
}

// memoryRun is a run's artifacts in memory.
type memoryRun struct {
	mu    sync.Mutex
	files map[string][]byte
}

func (run *memoryRun) Put(_ context.Context, name, path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	run.mu.Lock()
	defer run.mu.Unlock()
	if _, ok := run.files[name]; !ok {
		run.files[name] = data
	}
	return nil
}

func (run *memoryRun) Get(_ context.Context, name, destination string) (bool, error) {
	run.mu.Lock()
	data, ok := run.files[name]
	run.mu.Unlock()
	if !ok {
		return false, nil
	}
	return true, os.WriteFile(destination, data, 0644)
}

// The jobs of a run that cannot publish exchange results as run artifacts:
// the macOS job awaits the Linux job's unpublished result and resolves it,
// verified, and stops with the reason when the Linux job failed instead.
func TestRunArtifactsCarryUnpublishedResultsBetweenJobs(t *testing.T) {
	root, baseline := planWorkspace(t)
	recipe := func(fail bool) task.Task {
		return task.Task{
			Name: "recipe", Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
			Outputs: []string{"out"}, Tools: []string{"kitty"},
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{Arguments: []string{fmt.Sprint(fail)}}, nil
			},
			Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
				if fail {
					return nil, fmt.Errorf("the compiler crashed")
				}
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, []byte("built on linux"), 0644)
			},
		}
	}
	ctx := context.Background()
	run := &memoryRun{files: map[string][]byte{}}
	// A result no other job reads stays out of the run's artifacts, which a
	// job holds a limited number of.
	private := recipe(false)
	private.Name = "private"
	alone := testPlanner(t, root, baseline, role.Linux, Options{Run: run, Shared: []string{"recipe"}})
	if kept, err := alone.resolve(ctx, private); err != nil || kept.State != StateExecuted {
		t.Fatalf("private: %+v, %v", kept, err)
	}
	if len(run.files) != 0 {
		t.Fatalf("shared what no job reads: %v", slices.Collect(maps.Keys(run.files)))
	}
	linux := testPlanner(t, root, baseline, role.Linux, Options{Run: run, Shared: []string{"recipe"}})
	built, err := linux.resolve(ctx, recipe(false))
	if err != nil || built.State != StateExecuted {
		t.Fatalf("linux: %+v, %v", built, err)
	}
	if _, err := testPlanner(t, root, baseline, role.MacOS, Options{}).resolve(ctx, recipe(false)); err == nil || !strings.Contains(err.Error(), "its producer runs on") {
		t.Fatalf("macOS resolved a Linux miss without the run's artifacts: %v", err)
	}
	macOS := testPlanner(t, root, baseline, role.MacOS, Options{Run: run, Await: time.Second})
	handed, err := macOS.resolve(ctx, recipe(false))
	if err != nil || handed.State != StateHanded || handed.Key != built.Key || handed.Outputs["out"] != built.Outputs["out"] {
		t.Fatalf("macOS: %+v, %v; want the Linux job's %+v", handed, err, built)
	}
	path, err := macOS.fetch(ctx, "recipe", "out")
	if err != nil {
		t.Fatal(err)
	}
	if data, _ := os.ReadFile(path); string(data) != "built on linux" {
		t.Fatalf("staged %q", data)
	}

	failing := testPlanner(t, root, baseline, role.Linux, Options{Run: run, Shared: []string{"recipe"}})
	failing.tasks["recipe"] = recipe(true)
	if err := failing.resolveReady(ctx, recipe(true)); err == nil {
		t.Fatal("the failing build succeeded")
	}
	waiting := testPlanner(t, root, baseline, role.MacOS, Options{Run: run, Await: time.Minute})
	if _, err := waiting.resolve(ctx, recipe(true)); err == nil || !strings.Contains(err.Error(), "the compiler crashed") {
		t.Fatalf("want the Linux job's failure, got %v", err)
	}
}

func TestDebugIterationStopsWorkAndKeepsCompletedProducts(t *testing.T) {
	root, baseline := planWorkspace(t)
	ready := make(chan struct{})
	var retried bool
	build := func(name string, needs ...string) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
			Configuration: "debug", Outputs: []string{"out"}, Needs: needs,
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{Task: name}, nil
			},
			Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				if !retried {
					switch name {
					case "slow":
						return nil, env.Execute(ctx, []task.Action{{
							Name: "slow.test", Class: task.Test,
							Func: func(ctx context.Context, _ io.Writer) error {
								close(ready)
								<-ctx.Done()
								return ctx.Err()
							},
						}})
					case "compile":
						select {
						case <-ready:
							return nil, errors.New("source failed")
						case <-ctx.Done():
							return nil, ctx.Err()
						}
					}
				}
				path := filepath.Join(directory, "out")
				return map[string]string{"out": path}, os.WriteFile(path, []byte(name), 0600)
			},
		}
	}
	catalog := []task.Task{build("kept"), build("slow"), build("compile", "kept"),
		build("blocked", "compile"), build("later", "slow")}
	run := func() (*planner, error) {
		p := testPlanner(t, root, baseline, role.Linux, Options{FailFast: true})
		p.lookup = func(context.Context, string) (product.VerifiedProduct, error) {
			t.Error("debug task consulted the registry")
			return product.VerifiedProduct{}, product.ErrMissing
		}
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		_, err := recordedRun(t, ctx, p, catalog)
		return p, err
	}
	p, err := run()
	var failures *Failures
	if !errors.As(err, &failures) || failures.Failed != 1 || failures.Blocked != 1 {
		t.Fatalf("wrong verdict: %v", err)
	}
	for name, want := range map[string]string{
		"kept": StateExecuted, "slow": StateCancelled, "compile": StateFailed,
		"blocked": StateBlocked, "later": StateUnstarted,
	} {
		if got := p.results[name].State; got != want {
			t.Errorf("%s: %s, want %s", name, got, want)
		}
	}
	retried = true
	p, err = run()
	if err != nil || p.results["kept"].State != StateCached || p.results["slow"].State != StateExecuted {
		t.Fatalf("retry: %v, %+v", err, p.results)
	}
}

// One failure blocks only its dependents: an independent task still runs,
// and the run reports every failure.
func TestAFailureBlocksOnlyItsDependents(t *testing.T) {
	root, baseline := planWorkspace(t)
	build := func(name string, fail bool, needs ...string) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
			Outputs: []string{"out"}, Needs: needs,
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{Task: name}, nil
			},
			Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
				if fail {
					return nil, fmt.Errorf("%s broke", name)
				}
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, []byte(name), 0644)
			},
		}
	}
	catalog := []task.Task{
		build("first", true), build("second", true), build("dependent", false, "first"),
		build("transitive", false, "dependent"), build("independent", false),
	}
	selected := map[string]bool{}
	for _, t := range catalog {
		selected[t.Name] = true
	}
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	err := p.resolveAll(context.Background(), catalog, selected)
	if err == nil || !strings.Contains(err.Error(), "first broke") || !strings.Contains(err.Error(), "second broke") {
		t.Fatalf("want both failures, got %v", err)
	}
	want := map[string]string{
		"first": StateFailed, "second": StateFailed, "dependent": StateBlocked,
		"transitive": StateBlocked, "independent": StateExecuted,
	}
	for name, state := range want {
		if got := p.results[name].State; got != state {
			t.Errorf("%s: %s, want %s", name, got, state)
		}
	}
	if blocked := p.results["dependent"].Blocked; len(blocked) != 1 || blocked[0] != "first" {
		t.Errorf("dependent names %v as its cause", blocked)
	}
}

// Tasks that do not depend on each other resolve at once: each of these two
// finishes only once the other has started.
func TestIndependentTasksResolveConcurrently(t *testing.T) {
	root, baseline := planWorkspace(t)
	started := map[string]chan struct{}{"left": make(chan struct{}), "right": make(chan struct{})}
	build := func(name, other string) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) { return identity.Inputs{Task: name}, nil },
			Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
				close(started[name])
				select {
				case <-started[other]:
				case <-time.After(10 * time.Second):
					return nil, fmt.Errorf("%s ran alone", name)
				}
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, []byte(name), 0644)
			},
		}
	}
	catalog := []task.Task{build("left", "right"), build("right", "left")}
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	if err := p.resolveAll(context.Background(), catalog, map[string]bool{"left": true, "right": true}); err != nil {
		t.Fatal(err)
	}
}

// With Await, a dependency the patterns did not name comes from the job that
// names it: the run waits for its product and never builds it, while the
// named consumer builds here; an awaited product that never appears fails.
func TestAwaitedDependenciesComeFromTheRepository(t *testing.T) {
	root, baseline := planWorkspace(t)
	built := map[string]bool{}
	build := func(name string, needs ...string) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"}, Needs: needs,
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) { return identity.Inputs{Task: name}, nil },
			Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
				built[name] = true
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, []byte(name), 0644)
			},
		}
	}
	catalog := []task.Task{build("producer"), build("consumer", "producer")}
	selected := map[string]bool{"producer": true, "consumer": true}

	p := testPlanner(t, root, baseline, role.Linux, Options{Await: time.Minute})
	p.named["consumer"], p.poll = true, time.Millisecond
	lookups := 0
	p.lookup = func(_ context.Context, key string) (product.VerifiedProduct, error) {
		if p.results["producer"].Key != key {
			return product.VerifiedProduct{}, product.ErrMissing
		}
		if lookups++; lookups < 3 {
			return product.VerifiedProduct{}, product.ErrUnproven
		}
		return product.VerifiedProduct{Metadata: product.Metadata{TaskKey: key,
			Outputs: map[string]oci.Descriptor{"out": {Digest: digest.FromString("published")}}}}, nil
	}
	if err := p.resolveAll(context.Background(), catalog, selected); err != nil {
		t.Fatal(err)
	}
	if p.results["producer"].State != StateHit || built["producer"] || !built["consumer"] {
		t.Fatalf("producer %s, built %v", p.results["producer"].State, built)
	}

	// A reproduction checks the named consumer against its published
	// output. Its same-role prerequisite is still another job's product.
	clear(built)
	p = testPlanner(t, root, baseline, role.Linux, Options{Await: time.Minute, Reproduce: true})
	p.named["consumer"] = true
	p.lookup = func(_ context.Context, key string) (product.VerifiedProduct, error) {
		content := "consumer"
		if p.results["producer"].Key == key {
			content = "published"
		}
		return product.VerifiedProduct{Metadata: product.Metadata{TaskKey: key,
			Outputs: map[string]oci.Descriptor{"out": {Digest: digest.FromString(content)}}}}, nil
	}
	if err := p.resolveAll(t.Context(), catalog, selected); err != nil {
		t.Fatal(err)
	}
	if p.results["producer"].State != StateHit || built["producer"] || !built["consumer"] || p.results["consumer"].State != StateReproduced {
		t.Fatalf("producer %s, consumer %s, built %v", p.results["producer"].State, p.results["consumer"].State, built)
	}

	p = testPlanner(t, root, baseline, role.Linux, Options{Await: 10 * time.Millisecond})
	p.named["consumer"], p.poll = true, time.Millisecond
	err := p.resolveAll(context.Background(), catalog, selected)
	if err == nil || !strings.Contains(err.Error(), "no job published product") || p.results["consumer"].State != StateBlocked {
		t.Fatalf("want the await to fail and block the consumer, got %v", err)
	}

	// A producing job that ended without the product, as one that never got
	// a runner does, ends the wait long before its limit. A job still
	// running does not, and neither does a service that does not answer.
	ending := func(limit time.Duration, ended map[string]string, unanswered error) *planner {
		p := testPlanner(t, root, baseline, role.Linux, Options{Await: limit,
			Producers: map[string]string{"producer": "macos-arm64"},
			Ended:     func(context.Context) (map[string]string, error) { return ended, unanswered }})
		p.named["consumer"], p.poll = true, time.Millisecond
		return p
	}
	cancelled := map[string]string{"macos-arm64": "cancelled"}
	p = ending(time.Hour, cancelled, nil)
	err = p.resolveAll(t.Context(), catalog, selected)
	if err == nil || !strings.Contains(err.Error(), "job macos-arm64 ended (cancelled)") || p.results["consumer"].State != StateBlocked {
		t.Fatalf("want the ended job to end the wait, got %v", err)
	}
	for _, p := range []*planner{
		ending(10*time.Millisecond, map[string]string{"windows-x86_64": "cancelled"}, nil),
		ending(10*time.Millisecond, nil, errors.New("the service is away")),
	} {
		if err := p.resolveAll(t.Context(), catalog, selected); err == nil || !strings.Contains(err.Error(), "no job published product") {
			t.Fatalf("want the wait to last to its limit, got %v", err)
		}
	}
	// What the job published before it ended still arrives.
	p = ending(time.Hour, map[string]string{"macos-arm64": "failure"}, nil)
	p.lookup = func(_ context.Context, key string) (product.VerifiedProduct, error) {
		if p.results["producer"].Key != key || p.endedAt.IsZero() {
			return product.VerifiedProduct{}, product.ErrMissing
		}
		return product.VerifiedProduct{Metadata: product.Metadata{TaskKey: key,
			Outputs: map[string]oci.Descriptor{"out": {Digest: digest.FromString("published")}}}}, nil
	}
	if err := p.resolveAll(t.Context(), catalog, selected); err != nil || p.results["producer"].State != StateHit {
		t.Fatalf("want the ended job's product, got %s, %v", p.results["producer"].State, err)
	}
}

// A reproduction that rebuilds a task differently fails that task alone. Both
// copies of the output stay in the run's directory and the failure names the
// entry they disagree on. The stored product serves the consumer, which is
// rebuilt from it and judged on its own. A measurement is never repeated.
func TestAReproductionKeepsWhatDivergedAndJudgesEachTaskAlone(t *testing.T) {
	root, baseline := planWorkspace(t)
	packed := func(changed string) []byte {
		t.Helper()
		tree, output := t.TempDir(), filepath.Join(t.TempDir(), "out")
		for name, content := range map[string]string{"same": "same", "changed": changed} {
			if err := os.WriteFile(filepath.Join(tree, name), []byte(content), 0644); err != nil {
				t.Fatal(err)
			}
		}
		if err := archive.Write(tree, output); err != nil {
			t.Fatal(err)
		}
		data, err := os.ReadFile(output)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	stored, rebuilt := packed("stored"), packed("rebuilt")
	writes := map[string][]byte{"producer": rebuilt, "consumer": []byte("consumer"), "measure": []byte("a second timing")}
	published := map[string][]byte{"producer": stored, "consumer": []byte("consumer"), "measure": []byte("a timing")}
	built := map[string]bool{}
	var read []byte
	build := func(name string, needs ...string) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"}, Needs: needs,
			Measures: name == "measure",
			Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
				inputs := identity.Inputs{Task: name, Consumed: map[string]string{}}
				for _, need := range needs {
					consumed, err := env.Digest(need, "out")
					if err != nil {
						return inputs, err
					}
					inputs.Consumed[need] = consumed
				}
				return inputs, nil
			},
			Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				built[name] = true
				for _, need := range needs {
					path, err := env.Fetch(ctx, need, "out")
					if err != nil {
						return nil, err
					}
					if read, err = os.ReadFile(path); err != nil {
						return nil, err
					}
				}
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, writes[name], 0644)
			},
		}
	}
	catalog := []task.Task{build("producer"), build("consumer", "producer"), build("measure")}
	selected := map[string]bool{"producer": true, "consumer": true, "measure": true}
	p := testPlanner(t, root, baseline, role.Linux, Options{Reproduce: true, Prove: true})
	records := memory.New()
	var witnessed []string
	p.publisher = publisher{target: records, witness: func(_ context.Context, key string, _ digest.Digest) ([]byte, error) {
		p.mu.Lock()
		defer p.mu.Unlock()
		witnessed = append(witnessed, key)
		return []byte("proof"), nil
	}}
	p.lookup = func(_ context.Context, key string) (product.VerifiedProduct, error) {
		// Independent tasks resolve at once.
		p.mu.Lock()
		defer p.mu.Unlock()
		for name, content := range published {
			if result := p.results[name]; result != nil && result.Key == key {
				return product.VerifiedProduct{
					Manifest: oci.Descriptor{Digest: digest.FromString("the manifest of " + name)},
					Metadata: product.Metadata{TaskKey: key, Outputs: map[string]oci.Descriptor{"out": {
						MediaType: "application/octet-stream", Digest: digest.FromBytes(content), Size: int64(len(content)),
					}}},
				}, nil
			}
		}
		return product.VerifiedProduct{}, product.ErrMissing
	}
	p.materialize = func(_ context.Context, output oci.Descriptor, destination string) error {
		for _, content := range published {
			if digest.FromBytes(content) == output.Digest {
				return os.WriteFile(destination, content, 0644)
			}
		}
		return product.ErrMissing
	}
	err := p.resolveAll(t.Context(), catalog, selected)
	if err == nil || !strings.Contains(err.Error(), "changed differs") || strings.Contains(err.Error(), "same") {
		t.Fatalf("want the failure to name the one entry that differs, got %v", err)
	}
	producer, consumer, measure := p.results["producer"], p.results["consumer"], p.results["measure"]
	if producer.State != StateFailed || len(producer.Diverged) != 1 || producer.Diverged[0] != "out" ||
		producer.Outputs["out"] != digest.FromBytes(stored).String() {
		t.Fatalf("producer is %s, diverged %v, outputs %v", producer.State, producer.Diverged, producer.Outputs)
	}
	if consumer.State != StateReproduced || string(read) != string(stored) {
		t.Fatalf("consumer is %s and read the rebuilt producer: %v", consumer.State, string(read) == string(rebuilt))
	}
	if measure.State != StateHit || built["measure"] {
		t.Fatalf("measure is %s, executed %v", measure.State, built["measure"])
	}
	// Each result names the verified manifest of the stored product it
	// stands on, whether it reused, matched or diverged from it.
	for name, result := range map[string]*Result{"producer": producer, "consumer": consumer, "measure": measure} {
		if want := digest.FromString("the manifest of " + name).String(); result.Subject != want {
			t.Errorf("%s stands on manifest %q, want %s", name, result.Subject, want)
		}
	}
	kept := filepath.Join(p.session.Dir(), DifferencesDirectory, "producer")
	for name, want := range map[string][]byte{"out.stored": stored, "out.rebuilt": rebuilt} {
		if got, err := os.ReadFile(filepath.Join(kept, name)); err != nil || string(got) != string(want) {
			t.Errorf("%s does not hold that copy: %v", name, err)
		}
	}
	// Only the task that matched leaves a record: the one that diverged and
	// the one that was not repeated still owe their reproduction.
	for name, want := range map[string]bool{"consumer": true, "producer": false, "measure": false} {
		metadata := product.Metadata{TaskKey: p.results[name].Key, Outputs: map[string]oci.Descriptor{"out": {
			MediaType: "application/octet-stream", Digest: digest.FromBytes(published[name]), Size: int64(len(published[name])),
		}}}
		recorded, err := product.Reproduced(t.Context(), records, metadata, func(proof []byte, _ digest.Digest) error {
			if string(proof) != "proof" {
				return product.ErrUnproven
			}
			return nil
		})
		if err != nil || (recorded != "") != want {
			t.Errorf("%s has the reproduction record %q, want one: %t (%v)", name, recorded, want, err)
		}
	}
	if !slices.Equal(witnessed, []string{p.results["consumer"].Key}) {
		t.Errorf("signed reproduction records for %v", witnessed)
	}
}

// Beside the job that builds a product, a reproduction executes the task
// while the store still lacks the product and compares once that job
// publishes it. A product that differs fails its task alone, and the
// published one serves the consumer. A product no job publishes fails its
// task and blocks the consumer.
func TestAReproductionRunsBesideTheJobThatBuildsItsProducts(t *testing.T) {
	root, baseline := planWorkspace(t)
	var mu sync.Mutex
	built := map[string]bool{}
	var read []byte
	build := func(name string, needs ...string) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"}, Needs: needs,
			Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
				inputs := identity.Inputs{Task: name, Consumed: map[string]string{}}
				for _, need := range needs {
					consumed, err := env.Digest(need, "out")
					if err != nil {
						return inputs, err
					}
					inputs.Consumed[need] = consumed
				}
				return inputs, nil
			},
			Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				for _, need := range needs {
					path, err := env.Fetch(ctx, need, "out")
					if err != nil {
						return nil, err
					}
					if read, err = os.ReadFile(path); err != nil {
						return nil, err
					}
				}
				mu.Lock()
				built[name] = true
				mu.Unlock()
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, []byte(name), 0644)
			},
		}
	}
	catalog := []task.Task{build("producer"), build("consumer", "producer")}
	selected := map[string]bool{"producer": true, "consumer": true}
	// The other job publishes a task's product only once this run has
	// executed the task, and its proof one lookup after its manifest.
	beside := func(options Options, published map[string]string) *planner {
		clear(built)
		p := testPlanner(t, root, baseline, role.Linux, options)
		p.named["producer"], p.named["consumer"], p.poll = true, true, time.Millisecond
		seen := map[string]int{}
		p.lookup = func(_ context.Context, key string) (product.VerifiedProduct, error) {
			p.mu.Lock()
			defer p.mu.Unlock()
			mu.Lock()
			defer mu.Unlock()
			for name, content := range published {
				if result := p.results[name]; result == nil || result.Key != key || !built[name] {
					continue
				}
				if seen[name]++; seen[name] == 1 {
					return product.VerifiedProduct{}, product.ErrUnproven
				}
				return product.VerifiedProduct{
					Manifest: oci.Descriptor{Digest: digest.FromString("the manifest of " + name)},
					Metadata: product.Metadata{TaskKey: key, Outputs: map[string]oci.Descriptor{"out": {
						MediaType: "application/octet-stream", Digest: digest.FromString(content), Size: int64(len(content)),
					}}},
				}, nil
			}
			return product.VerifiedProduct{}, product.ErrMissing
		}
		p.materialize = func(_ context.Context, output oci.Descriptor, destination string) error {
			for _, content := range published {
				if digest.FromString(content) == output.Digest {
					return os.WriteFile(destination, []byte(content), 0644)
				}
			}
			return product.ErrMissing
		}
		return p
	}

	p := beside(Options{Await: time.Minute, Reproduce: true}, map[string]string{"producer": "producer", "consumer": "consumer"})
	if err := p.resolveAll(t.Context(), catalog, selected); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"producer", "consumer"} {
		result := p.results[name]
		if want := digest.FromString("the manifest of " + name).String(); result.State != StateReproduced || result.Subject != want || result.Miss != "" {
			t.Fatalf("%s is %s on manifest %q with the miss %q", name, result.State, result.Subject, result.Miss)
		}
	}

	// The job published another producer than this run rebuilt.
	p = beside(Options{Await: time.Minute, Reproduce: true}, map[string]string{"producer": "published", "consumer": "consumer"})
	err := p.resolveAll(t.Context(), catalog, selected)
	producer, consumer := p.results["producer"], p.results["consumer"]
	if err == nil || producer.State != StateFailed || len(producer.Diverged) != 1 ||
		producer.Outputs["out"] != digest.FromString("published").String() {
		t.Fatalf("producer is %s, diverged %v, outputs %v: %v", producer.State, producer.Diverged, producer.Outputs, err)
	}
	if consumer.State != StateReproduced || string(read) != "published" {
		t.Fatalf("consumer is %s and read %q", consumer.State, read)
	}

	// No job publishes the producer.
	p = beside(Options{Await: 10 * time.Millisecond, Reproduce: true}, map[string]string{"consumer": "consumer"})
	err = p.resolveAll(t.Context(), catalog, selected)
	if err == nil || !strings.Contains(err.Error(), "no job published product") ||
		!built["producer"] || p.results["producer"].State != StateFailed || p.results["consumer"].State != StateBlocked {
		t.Fatalf("producer %s, consumer %s, built %v: %v", p.results["producer"].State, p.results["consumer"].State, built, err)
	}

	// Without a job to wait for, a product the store lacks has nothing to
	// be compared with, and the task is not executed.
	p = beside(Options{Reproduce: true}, nil)
	err = p.resolveAll(t.Context(), catalog, selected)
	if err == nil || !strings.Contains(err.Error(), "reproduction compares against stored products") || built["producer"] {
		t.Fatalf("built %v: %v", built, err)
	}
}

// A developer machine on a revision CI is still producing waits for the
// product with --wait-for-ci, stops when the run finishes without it, and
// is told once about the run when it is not waiting.
func TestDevelopersWaitForTheCIRunProducingTheirRevision(t *testing.T) {
	var mu sync.Mutex
	status := "in_progress"
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, _ *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		fmt.Fprintf(writer, `{"id":7,"html_url":"https://ci/7","status":%q}`, status)
	}))
	defer server.Close()
	previous := cirun.API
	cirun.API = server.URL
	defer func() { cirun.API = previous }()

	root, baseline := planWorkspace(t)
	recipe := task.Task{
		Name: "recipe", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"},
		Run: func(context.Context, *task.Env, string) (map[string]string, error) {
			t.Fatal("built a product CI is producing")
			return nil, nil
		},
	}
	building := func(context.Context) (cirun.Run, bool) {
		return cirun.Run{ID: 7, URL: "https://ci/7", Status: "in_progress"}, true
	}
	ctx := context.Background()

	waiting := testPlanner(t, root, baseline, role.Linux, Options{WaitForCI: time.Minute})
	waiting.producing, waiting.poll = building, 10*time.Millisecond
	lookups := 0
	waiting.lookup = func(context.Context, string) (product.VerifiedProduct, error) {
		if lookups++; lookups < 3 {
			return product.VerifiedProduct{}, product.ErrMissing
		}
		return product.VerifiedProduct{Outputs: map[string]oci.Descriptor{"out": {Digest: digest.FromString("ci")}}}, nil
	}
	if result, err := waiting.resolve(ctx, recipe); err != nil || result.State != StateHit {
		t.Fatalf("got %+v, %v; want CI's product", result, err)
	}

	mu.Lock()
	status = "completed"
	mu.Unlock()
	stopped := testPlanner(t, root, baseline, role.Linux, Options{WaitForCI: time.Minute})
	stopped.producing, stopped.poll = building, 10*time.Millisecond
	if _, err := stopped.resolve(ctx, recipe); err == nil || !strings.Contains(err.Error(), "CI run 7 finished without publishing") {
		t.Fatalf("want the finished run named, got %v", err)
	}

	// A final lookup after the producer stops must still verify the proof.
	rejected := testPlanner(t, root, baseline, role.Linux, Options{WaitForCI: time.Minute})
	rejected.producing = building
	tries := 0
	rejected.lookup = func(context.Context, string) (product.VerifiedProduct, error) {
		tries++
		if tries <= 2 {
			return product.VerifiedProduct{}, product.ErrMissing
		}
		return product.VerifiedProduct{}, fmt.Errorf("invalid proof")
	}
	if _, err := rejected.resolve(ctx, recipe); err == nil || !strings.Contains(err.Error(), "invalid proof") {
		t.Fatalf("final verification: %v", err)
	}

	var log strings.Builder
	told := testPlanner(t, root, baseline, role.Linux, Options{})
	told.producing, told.Log = building, &log
	told.ciProducing(ctx, recipe)
	told.ciProducing(ctx, recipe)
	if count := strings.Count(log.String(), "CI run 7 is still producing"); count != 1 {
		t.Fatalf("told %d times: %q", count, log.String())
	}
}

// Tasks resolving at once that read one producer's tree all get it,
// extracted once, and only when the host can start an action: a tree written
// while Windows opens the checkout to its containers can stay closed to them.
func TestConcurrentTasksShareOneExtractedTree(t *testing.T) {
	root, baseline := planWorkspace(t)
	var ready atomic.Bool
	producer := task.Task{
		// Of no role, it asks nothing of the host, like one the store holds.
		Name: "prebuilt", Recipe: identity.Module + "/internal/recipe", Outputs: []string{"tree"},
		Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
			content := filepath.Join(directory, "content")
			if err := os.MkdirAll(content, 0755); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(content, "lib.a"), []byte("archive"), 0644); err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": tree}, archive.Write(content, tree)
		},
	}
	catalog := []task.Task{producer}
	selected := map[string]bool{"prebuilt": true}
	for index := range 8 {
		name := fmt.Sprintf("consumer-%d", index)
		catalog = append(catalog, task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"}, Needs: []string{"prebuilt"},
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{Arguments: []string{name}}, nil
			},
			Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				if !ready.Load() {
					return nil, errors.New("extracts a tree before the host can start an action")
				}
				tree, err := env.Tree(ctx, "prebuilt")
				if err != nil {
					return nil, err
				}
				if data, err := os.ReadFile(filepath.Join(tree, "lib.a")); err != nil || string(data) != "archive" {
					return nil, fmt.Errorf("read %q, %v", data, err)
				}
				output := filepath.Join(directory, "out")
				return map[string]string{"out": output}, os.WriteFile(output, nil, 0644)
			},
		})
		selected[name] = true
	}
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	var once sync.Once
	p.sandboxed = func(context.Context) error {
		once.Do(func() {
			time.Sleep(20 * time.Millisecond)
			ready.Store(true)
		})
		return nil
	}
	session := Session{planner: p}
	defer session.Close()
	if err := p.resolveAll(context.Background(), catalog, selected); err != nil {
		t.Fatal(err)
	}
	entries, err := os.ReadDir(filepath.Dir(layout.Tree(root, "digest")))
	if err != nil || len(entries) != 1 {
		t.Fatalf("the checkout holds %d trees, %v", len(entries), err)
	}
}

func TestPolicyRechecksStoredEvidence(t *testing.T) {
	root, baseline := planWorkspace(t)
	builds := 0
	recipe := task.Task{Name: "evidence", Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"imports"},
		Run: func(_ context.Context, _ *task.Env, dir string) (map[string]string, error) {
			builds++
			name := filepath.Join(dir, "imports")
			return map[string]string{"imports": name}, os.WriteFile(name, []byte("Provider"), 0644)
		},
	}
	first := testPlanner(t, root, baseline, role.Linux, Options{})
	if err := first.resolveReady(t.Context(), recipe); err != nil {
		t.Fatal(err)
	}
	recipe.Verify = func(outputs map[string]string, read func(string) (string, error)) error {
		name, err := read("imports")
		if err != nil {
			return err
		}
		data, err := os.ReadFile(name)
		if err != nil {
			return err
		}
		return fmt.Errorf("undeclared %s", data)
	}
	next := testPlanner(t, root, baseline, role.Linux, Options{})
	err := next.resolveReady(t.Context(), recipe)
	if err == nil || err.Error() != "undeclared Provider" || builds != 1 || next.results["evidence"].State != StateFailed || first.results["evidence"].Key != next.results["evidence"].Key {
		t.Fatalf("cached policy change: %v, %d builds", err, builds)
	}
}

func TestAwaitVisibilityAndDeadline(t *testing.T) {
	for _, tc := range []struct {
		name                   string
		limit, manifest, proof time.Duration
		wantPolls              int
	}{
		{"late proof", time.Minute, 0, 500 * time.Millisecond, 2},
		{"at deadline", 2 * time.Second, time.Second, 2 * time.Second, 2},
		{"slow producer", 10 * time.Minute, 9 * time.Minute, 9*time.Minute + time.Second, 40},
	} {
		t.Run(tc.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				start := time.Now()
				p := &planner{Options: Options{Log: io.Discard}, poll: 20 * time.Second}
				p.lookup = func(context.Context, string) (product.VerifiedProduct, error) {
					elapsed := time.Since(start)
					if elapsed < tc.manifest {
						return product.VerifiedProduct{}, product.ErrMissing
					}
					if elapsed < tc.proof {
						return product.VerifiedProduct{}, product.ErrUnproven
					}
					return product.VerifiedProduct{Metadata: product.Metadata{TaskKey: "verified"}}, nil
				}
				got, polls, err := p.await(t.Context(), task.Task{Name: "producer"}, "0123456789abcdef", tc.limit, false)
				if err != nil || got.TaskKey != "verified" || polls > tc.wantPolls || time.Since(start) > tc.limit || time.Since(start) > tc.proof+24*time.Second {
					t.Fatalf("after %s, %d polls: %v", time.Since(start), polls, err)
				}
			})
		})
	}
}

func TestDownstreamDepth(t *testing.T) {
	order := []task.Task{
		{Name: "base"}, {Name: "leaf", Needs: []string{"base"}},
		{Name: "library", Needs: []string{"base"}}, {Name: "runtime", Needs: []string{"library"}},
		{Name: "validation", Needs: []string{"runtime", "base"}},
	}
	order = append(order, task.Task{Name: "display", Hardware: "seat", Needs: []string{"validation"}})
	d := downstreamDepth(order, true)
	if d["base"] != 3 || d["library"] != 2 || d["runtime"] != 1 || d["leaf"] != 0 {
		t.Fatal(d)
	}
	if local := downstreamDepth(order, false); local["base"] != 4 || local["validation"] != 1 {
		t.Fatal(local)
	}
}

// A blocked consumer must not delay staging, and a transfer still in
// flight must not delay deriving that consumer's key.
func TestPeerTreeStagesDuringPrerequisiteWait(t *testing.T) {
	root, baseline := planWorkspace(t)
	// Bound a deadlock if the dependency and transfer wait for one another.
	ctx, cancel := context.WithTimeout(t.Context(), time.Minute)
	started, release := make(chan struct{}), make(chan struct{})
	var transfers atomic.Int32
	const payload = "verified tree"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if transfers.Add(1) == 1 {
			close(started)
		}
		select {
		case <-release:
			io.WriteString(w, payload)
		case <-ctx.Done():
		}
	}))
	defer server.Close()
	defer cancel()
	repo, err := product.OpenRepository(strings.TrimPrefix(server.URL, "http://")+"/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	repo.PlainHTTP = true
	p := testPlanner(t, root, baseline, role.Linux, Options{Publish: true, Await: time.Minute, Repository: repo, Shared: []string{"consumer"}})
	p.named["consumer"] = true
	p.lookup = func(_ context.Context, key string) (product.VerifiedProduct, error) {
		return product.VerifiedProduct{Metadata: product.Metadata{TaskKey: key, Outputs: map[string]oci.Descriptor{
			"tree": {Digest: digest.FromString(payload), Size: int64(len(payload)), MediaType: "application/octet-stream"},
		}}}, nil
	}
	catalog, selected := publicationChain("peer", "consumer")
	catalog[0].Outputs = []string{"tree"}
	catalog[1].Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
		select {
		case <-started:
			close(release)
		case <-ctx.Done():
			return identity.Inputs{}, ctx.Err()
		}
		return identity.Inputs{}, nil
	}
	catalog[1].Verify = func(_ map[string]string, fetch func(string) (string, error)) error {
		path, err := p.fetchFor(ctx, "consumer", "peer", "tree")
		if err != nil {
			return err
		}
		data, err := os.ReadFile(path)
		if string(data) != payload {
			return fmt.Errorf("got %q", data)
		}
		return err
	}
	if err := p.resolveAll(ctx, catalog, selected); err != nil {
		t.Fatal(err)
	}
	if transfers.Load() != 1 || p.priority["consumer"] <= p.priority["peer"] {
		t.Fatalf("transfers=%d priorities=%v", transfers.Load(), p.priority)
	}
}
