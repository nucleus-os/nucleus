package plan

import (
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
	"oras.land/oras-go/v2/content/memory"
	"oras.land/oras-go/v2/errdef"
)

func testPublisher(target oras.Target, prove func(context.Context, string, digest.Digest) error) publisher {
	return publisher{target: target, uploads: product.NewUploads(target), sign: func(ctx context.Context, key string, d digest.Digest) ([]byte, error) {
		return []byte("proof"), prove(ctx, key, d)
	}}
}

type slowBlobs struct{ *memory.Store }

func (s slowBlobs) Push(ctx context.Context, desc oci.Descriptor, data io.Reader) error {
	if desc.MediaType == "application/octet-stream" {
		time.Sleep(3 * time.Second)
	}
	return s.Store.Push(ctx, desc, data)
}

// A five-task chain takes 30s on a virtual clock if every local read
// waits for publication. With local reads the first compile and upload
// precede five serial proofs. The other four compiles and uploads overlap.
func TestFiveStagePublicationChain(t *testing.T) {
	root, baseline := planWorkspace(t)
	p := testPlanner(t, root, baseline, role.Linux, Options{Publish: true})
	p.publisher = testPublisher(slowBlobs{memory.New()}, func(context.Context, string, digest.Digest) error {
		time.Sleep(2 * time.Second)
		return nil
	})
	catalog, selected := publicationChain("wire", "server", "support", "objects", "program")
	admitOutsideBubble(t, p)
	synctest.Test(t, func(t *testing.T) {
		start := time.Now()
		if err := p.resolveAll(t.Context(), catalog, selected); err != nil {
			t.Fatal(err)
		}
		if elapsed := time.Since(start); elapsed != 14*time.Second {
			t.Fatalf("five-stage chain took %s", elapsed)
		}
	})
}

// admitOutsideBubble takes the checkout for p before a test resolves on a
// virtual clock. The first task a command executes opens its run, whose
// signal and pulse goroutines outlive the resolution and so cannot start
// inside the bubble. Nor can the channel that reports the run's
// cancellation, which each task watches and the test's end closes: a
// context makes it when it is first watched.
func admitOutsideBubble(t *testing.T, p *planner) {
	t.Helper()
	if err := p.admit(t.Context()); err != nil {
		t.Fatal(err)
	}
	p.session.Context().Done()
}

func publicationChain(names ...string) ([]task.Task, map[string]bool) {
	var catalog []task.Task
	selected := map[string]bool{}
	for _, name := range names {
		build := task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
			Outputs: []string{"out"},
			Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
				time.Sleep(time.Second)
				path := filepath.Join(dir, "out")
				return map[string]string{"out": path}, os.WriteFile(path, []byte(name), 0600)
			},
		}
		if len(catalog) > 0 {
			need := catalog[len(catalog)-1].Name
			build.Needs = []string{need}
			build.Inputs = func(_ context.Context, env *task.Env) (identity.Inputs, error) {
				sum, err := env.Digest(need, "out")
				return identity.Inputs{Consumed: map[string]string{need: sum}}, err
			}
		}
		catalog = append(catalog, build)
		selected[name] = true
	}
	return catalog, selected
}

// Another job needs the certified product, even when this job already
// has local bytes. Hold the proof open long enough for every runnable
// task to progress on the virtual clock.
func TestAwaitedTaskRequiresPublishedInputs(t *testing.T) {
	root, baseline := planWorkspace(t)
	catalog, selected := publicationChain("library", "program")
	p := testPlanner(t, root, baseline, role.Linux, Options{Publish: true, Await: time.Minute})
	p.named["library"] = true
	store := memory.New()
	p.publisher = testPublisher(store, func(context.Context, string, digest.Digest) error {
		time.Sleep(time.Second)
		return nil
	})
	p.lookup = func(ctx context.Context, key string) (product.VerifiedProduct, error) {
		p.mu.Lock()
		library := p.results["library"].Key
		p.mu.Unlock()
		if key == library {
			return product.VerifiedProduct{}, product.ErrMissing
		}
		if _, err := store.Resolve(ctx, "sha256-"+library); err != nil {
			return product.VerifiedProduct{}, errors.New("awaited task used an unpublished input")
		}
		return product.VerifiedProduct{Metadata: product.Metadata{TaskKey: key,
			Outputs: map[string]oci.Descriptor{"out": {Digest: digest.FromString("published")}}}}, nil
	}
	admitOutsideBubble(t, p)
	synctest.Test(t, func(t *testing.T) {
		if err := p.resolveAll(t.Context(), catalog, selected); err != nil {
			t.Fatal(err)
		}
		if r := p.results["program"]; !r.Awaited || r.State != StateHit {
			t.Fatalf("program: %+v", r)
		}
	})
}

type observedUpload struct {
	*memory.Store
	staged chan struct{}
}

func (store *observedUpload) Push(ctx context.Context, desc oci.Descriptor, data io.Reader) error {
	err := store.Store.Push(ctx, desc, data)
	if err == nil && desc.Digest == digest.FromString("one linked") {
		close(store.staged)
	}
	return err
}

// Hold the library proof until the program has read the library and
// uploaded its own bytes. A publisher that serializes the build with
// signing cannot make progress here.
func TestPublicationOverlapsVerifiedLocalWork(t *testing.T) {
	for _, mode := range []string{"success", "refuse proof", "cancel", "bad evidence"} {
		t.Run(mode, func(t *testing.T) {
			root, baseline := planWorkspace(t)
			writeSource(t, root, "one")
			catalog := editCatalog(root, 0)
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			defer cancel()
			store := &observedUpload{Store: memory.New(), staged: make(chan struct{})}
			p := testPlanner(t, root, baseline, role.Linux, Options{Publish: true, Attempt: "42-1"})
			verified := make(chan struct{})
			catalog[0].Verify = func(_ map[string]string, _ func(string) (string, error)) error {
				if mode == "bad evidence" {
					return errors.New("bad evidence")
				}
				close(verified)
				return nil
			}
			link := catalog[1].Run
			catalog[1].Run = func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
				select {
				case <-verified:
					return link(ctx, env, dir)
				default:
					return nil, errors.New("linked before verification")
				}
			}
			p.publisher = testPublisher(store, func(ctx context.Context, key string, _ digest.Digest) error {
				p.mu.Lock()
				library := p.results["library"].Key
				p.mu.Unlock()
				if key != library {
					_, err := store.Resolve(ctx, "sha256-"+library)
					return err
				}
				select {
				case <-store.staged:
				case <-ctx.Done():
					return ctx.Err()
				}
				switch mode {
				case "refuse proof":
					return errors.New("signing unavailable")
				case "cancel":
					cancel()
					return ctx.Err()
				}
				return nil
			})
			directory, err := recordedRun(t, ctx, p, catalog)
			summary := summarized(t, directory)
			if errors.Is(ctx.Err(), context.DeadlineExceeded) {
				t.Fatal("consumer could not stage while the library proof was in flight")
			}
			if mode == "success" {
				if err != nil || summary.Tasks[StateExecuted] != 2 {
					t.Fatalf("publish: %v, tasks %v", err, summary.Tasks)
				}
				for _, r := range p.results {
					tag, err := store.Resolve(ctx, "sha256-"+r.Key)
					if err != nil || r.Subject != tag.Digest.String() || r.Subject == "" {
						t.Fatalf("%s: missing final tag %s: %v", r.Task, r.Subject, err)
					}
				}
				return
			}
			if err == nil {
				t.Fatal("run accepted a failed publication")
			}
			if summary.ReusableSeconds != 0 {
				t.Fatalf("unpublished tasks counted as reusable: %v", summary.ReusableSeconds)
			}
			for _, r := range p.results {
				if _, err := store.Resolve(t.Context(), "sha256-"+r.Key); !errors.Is(err, errdef.ErrNotFound) {
					t.Fatalf("%s escaped: %v", r.Task, err)
				}
			}
			if mode == "cancel" {
				if !errors.Is(err, context.Canceled) || summary.Tasks["failed"] != 0 {
					t.Fatalf("cancel: %v, tasks %v", err, summary.Tasks)
				}
				return
			}
			if summary.Tasks[StateFailed] != 1 || summary.Tasks[StateBlocked] != 1 {
				t.Fatalf("failed producer did not block the program: %v", summary.Tasks)
			}
			reason, failed, err := product.Failed(ctx, store, "42-1", p.results["library"].Key)
			if err != nil || !failed || !strings.Contains(reason, p.results["library"].Error) {
				t.Fatalf("failure record: %q, %v", reason, err)
			}
			if mode == "bad evidence" && summary.Spans["upload"].Count != 0 {
				t.Fatal("unverified output reached staging")
			}
		})
	}
}

func TestFailureAtFinalPublicationBlocksThroughAHit(t *testing.T) {
	root, baseline := planWorkspace(t)
	p := testPlanner(t, root, baseline, role.Linux, Options{Publish: true})
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	finished := make(chan struct{})
	build := func(name string, needs ...string) task.Task {
		return task.Task{
			Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
			Outputs: []string{"out"}, Needs: needs,
			Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
				return identity.Inputs{}, nil
			},
			Run: func(_ context.Context, _ *task.Env, dir string) (map[string]string, error) {
				if name == "leaf" {
					close(finished)
				}
				path := filepath.Join(dir, "out")
				return map[string]string{"out": path}, os.WriteFile(path, []byte(name), 0600)
			},
		}
	}
	store := memory.New()
	p.lookup = func(_ context.Context, key string) (product.VerifiedProduct, error) {
		p.mu.Lock()
		defer p.mu.Unlock()
		if r := p.results["middle"]; r != nil && r.Key == key {
			return product.VerifiedProduct{}, nil
		}
		return product.VerifiedProduct{}, product.ErrMissing
	}
	p.publisher = testPublisher(store, func(ctx context.Context, key string, _ digest.Digest) error {
		p.mu.Lock()
		base := p.results["base"]
		p.mu.Unlock()
		if base != nil && key == base.Key {
			select {
			case <-finished:
				return errors.New("proof rejected")
			case <-ctx.Done():
				return ctx.Err()
			}
		}
		return nil
	})
	_, err := recordedRun(t, ctx, p, []task.Task{
		build("base"), build("middle", "base"), build("leaf", "middle"), build("independent"),
	})
	if err == nil || ctx.Err() != nil || p.results["base"].Error != "publish: proof rejected" {
		t.Fatalf("base: %v, result %v", err, p.results["base"])
	}
	for _, name := range []string{"middle", "leaf"} {
		r := p.results[name]
		if r.State != StateBlocked || r.Subject != "" {
			t.Fatalf("%s settled as %s with subject %q", name, r.State, r.Subject)
		}
	}
	if r := p.results["independent"]; r.State != StateExecuted || r.Subject == "" {
		t.Fatalf("unrelated task: %+v", r)
	}
}
