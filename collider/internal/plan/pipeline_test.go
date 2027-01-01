package plan

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	digest "github.com/opencontainers/go-digest"
	"oras.land/oras-go/v2/content/memory"
)

// patience bounds a wait that only a defect makes long.
const patience = 10 * time.Second

func reached(signal <-chan struct{}, what string) error {
	select {
	case <-signal:
		return nil
	case <-time.After(patience):
		return errors.New("never saw " + what)
	}
}

func wrote(directory, slot, body string) (string, error) {
	path := filepath.Join(directory, slot)
	return path, os.WriteFile(path, []byte(body), 0644)
}

// library hands its module on, then runs finish before it returns.
func library(name string, finish func(ctx context.Context, directory string) error) task.Task {
	return task.Task{
		Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
		Outputs: []string{"module", "objects"}, Early: []string{"module"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) { return identity.Inputs{Task: name}, nil },
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			module, err := wrote(directory, "module", name+" module")
			if err != nil {
				return nil, err
			}
			if err := env.Offer(map[string]string{"module": module}); err != nil {
				return nil, err
			}
			if err := finish(ctx, directory); err != nil {
				return nil, err
			}
			objects, err := wrote(directory, "objects", name+" objects")
			return map[string]string{"module": module, "objects": objects}, err
		},
	}
}

// client reads slot of the library need, declares that it reads the module
// alone, and calls run once it has it.
func client(name, need, slot string, run func(ctx context.Context) error) task.Task {
	return task.Task{
		Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe",
		Outputs: []string{"out"}, Needs: []string{need}, Reads: map[string][]string{need: {"module"}},
		Inputs: func(_ context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(need, slot)
			return identity.Inputs{Task: name, Consumed: map[string]string{need: digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			path, err := env.Fetch(ctx, need, slot)
			if err != nil {
				return nil, err
			}
			if body, err := os.ReadFile(path); err != nil || string(body) != need+" "+slot {
				return nil, fmt.Errorf("read %q: %v", body, err)
			}
			if err := run(ctx); err != nil {
				return nil, err
			}
			out, err := wrote(directory, "out", name)
			return map[string]string{"out": out}, err
		},
	}
}

// linker needs all of a library and of its client.
func linker(name string, needs ...string) task.Task {
	return task.Task{
		Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/recipe", Outputs: []string{"out"}, Needs: needs,
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) { return identity.Inputs{Task: name}, nil },
		Run: func(_ context.Context, _ *task.Env, directory string) (map[string]string, error) {
			out, err := wrote(directory, "out", name)
			return map[string]string{"out": out}, err
		},
	}
}

func resolveTasks(p *planner, tasks ...task.Task) error {
	return resolveWithin(context.Background(), p, tasks...)
}

func resolveWithin(ctx context.Context, p *planner, tasks ...task.Task) error {
	selected := map[string]bool{}
	for _, t := range tasks {
		p.tasks[t.Name], selected[t.Name], p.named[t.Name] = t, true, true
	}
	return p.resolveAll(ctx, tasks, selected)
}

func states(t *testing.T, p *planner, want map[string]string) {
	t.Helper()
	for name, state := range want {
		if got := p.results[name].State; got != state {
			t.Errorf("%s is %s, want %s: %s", name, got, state, p.results[name].Error)
		}
	}
}

// The library ends only once its client has run, which only a client that
// starts on the module can do. What needs the objects still waits.
func TestAClientStartsOnAModuleWhileItsObjectsCompile(t *testing.T) {
	for _, publish := range []bool{false, true} {
		t.Run(fmt.Sprintf("publish=%v", publish), func(t *testing.T) {
			root, baseline := planWorkspace(t)
			ran, finished := make(chan struct{}), make(chan struct{})
			p := testPlanner(t, root, baseline, role.Linux, Options{Publish: publish})
			if publish {
				p.publisher = testPublisher(memory.New(), func(context.Context, string, digest.Digest) error { return nil })
			}
			link := linker("link", "library", "client")
			run := link.Run
			link.Run = func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
				select {
				case <-finished:
				default:
					return nil, errors.New("linked before the library ended")
				}
				return run(ctx, env, directory)
			}
			err := resolveTasks(p,
				library("library", func(context.Context, string) error {
					defer close(finished)
					return reached(ran, "the client run")
				}),
				client("client", "library", "module", func(context.Context) error { close(ran); return nil }),
				link)
			if err != nil {
				t.Fatal(err)
			}
			states(t, p, map[string]string{"library": StateExecuted, "client": StateExecuted, "link": StateExecuted})
		})
	}
}

// A library that fails after it handed its module on stops its client,
// whose work is discarded, and blocks all that depends on either.
func TestALateFailureDiscardsWhatStartedOnTheModule(t *testing.T) {
	for _, ends := range []string{"while the client runs", "after the client ended", "after the client failed"} {
		t.Run(ends, func(t *testing.T) {
			root, baseline := planWorkspace(t)
			started := make(chan struct{})
			p := testPlanner(t, root, baseline, role.Linux, Options{Publish: true})
			var signed sync.Map
			p.publisher = testPublisher(memory.New(), func(_ context.Context, key string, _ digest.Digest) error {
				signed.Store(key, true)
				return nil
			})
			err := resolveTasks(p,
				library("library", func(context.Context, string) error {
					if err := reached(started, "the client start"); err != nil {
						return err
					}
					return errors.New("the body does not compile")
				}),
				client("client", "library", "module", func(ctx context.Context) error {
					close(started)
					switch ends {
					case "while the client runs":
						if err := reached(ctx.Done(), "the client's cancellation"); err != nil {
							t.Error(err)
						}
						return ctx.Err()
					case "after the client failed":
						return errors.New("the client does not compile")
					}
					return nil
				}),
				client("second", "library", "module", func(context.Context) error { return nil }),
				linker("link", "client"), linker("independent"))
			if err == nil || !strings.Contains(err.Error(), "the body does not compile") || strings.Contains(err.Error(), "client") {
				t.Fatalf("want the library's failure alone, got %v", err)
			}
			states(t, p, map[string]string{
				"library": StateFailed, "client": StateBlocked, "second": StateBlocked, "link": StateBlocked, "independent": StateExecuted,
			})
			if blocked := p.results["client"].Blocked; len(blocked) != 1 || blocked[0] != "library" {
				t.Errorf("the client names %v as its cause", blocked)
			}
			for _, name := range []string{"library", "client", "second"} {
				key := p.results[name].Key
				if key == "" && name == "second" {
					// The library failed before this one started.
					continue
				}
				if _, found, err := product.LoadLocal(t.Context(), key); err != nil || found == product.Present {
					t.Errorf("%s was kept: %v", name, err)
				}
				if _, published := signed.Load(key); published {
					t.Errorf("%s was published", name)
				}
			}
			if _, published := signed.Load(p.results["independent"].Key); !published {
				t.Error("the failure kept an unrelated task from publishing")
			}
		})
	}
}

// A command that is interrupted while a client works on an early module ends,
// and keeps neither the library nor what the client made of it.
func TestAnInterruptDiscardsWhatStartedOnTheModule(t *testing.T) {
	for _, ends := range []string{"while the client runs", "after the client ended"} {
		t.Run(ends, func(t *testing.T) {
			root, baseline := planWorkspace(t)
			p := testPlanner(t, root, baseline, role.Linux, Options{Publish: true})
			p.publisher = testPublisher(memory.New(), func(_ context.Context, key string, _ digest.Digest) error {
				t.Errorf("published %s", key)
				return nil
			})
			ctx, interrupt := context.WithCancel(t.Context())
			defer interrupt()
			ran := make(chan struct{})
			ended := make(chan error, 1)
			go func() {
				ended <- resolveWithin(ctx, p,
					library("library", func(ctx context.Context, _ string) error {
						if err := reached(ran, "the client run"); err != nil {
							return err
						}
						interrupt()
						<-ctx.Done()
						return ctx.Err()
					}),
					client("client", "library", "module", func(ctx context.Context) error {
						close(ran)
						if ends == "after the client ended" {
							return nil
						}
						if err := reached(ctx.Done(), "the interrupt"); err != nil {
							t.Error(err)
						}
						return ctx.Err()
					}),
					linker("link", "library", "client"))
			}()
			select {
			case err := <-ended:
				if err == nil {
					t.Fatal("the interrupted command succeeded")
				}
			case <-time.After(patience):
				t.Fatal("the interrupted command never ended")
			}
			for _, name := range []string{"library", "client", "link"} {
				if state := p.results[name].State; state == StateExecuted || state == StateHit {
					t.Errorf("%s is %s", name, state)
				}
				if key := p.results[name].Key; key != "" {
					if _, found, err := product.LoadLocal(t.Context(), key); err != nil || found == product.Present {
						t.Errorf("%s was kept: %v", name, err)
					}
				}
			}
		})
	}
}

// A library hands all of its early outputs on together. One that leaves an
// output out fails before a client can start on the others.
func TestALibraryHandsOnEveryEarlyOutput(t *testing.T) {
	root, baseline := planWorkspace(t)
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	partial := library("library", func(context.Context, string) error { return nil })
	partial.Outputs, partial.Early = append(partial.Outputs, "interface"), append(partial.Early, "interface")
	err := resolveTasks(p, partial,
		client("client", "library", "module", func(context.Context) error {
			t.Error("the client started")
			return nil
		}))
	if err == nil || !strings.Contains(err.Error(), "without interface") {
		t.Fatalf("handed on a module without its interface: %v", err)
	}
	states(t, p, map[string]string{"library": StateFailed, "client": StateBlocked})
}

// A client that declares what it reads can read nothing else, even of a
// library that has ended.
func TestAClientReadsOnlyWhatItDeclares(t *testing.T) {
	root, baseline := planWorkspace(t)
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	err := resolveTasks(p,
		library("library", func(context.Context, string) error { return nil }),
		client("client", "library", "objects", func(context.Context) error { return nil }))
	if err == nil || !strings.Contains(err.Error(), "does not declare") {
		t.Fatalf("read the objects undeclared: %v", err)
	}
}

// Clients compiled against the bytes that were handed on, so a library that
// returns others fails.
func TestALibraryReturnsWhatItHandedOn(t *testing.T) {
	root, baseline := planWorkspace(t)
	p := testPlanner(t, root, baseline, role.Linux, Options{})
	err := resolveTasks(p,
		library("library", func(_ context.Context, directory string) error {
			// A new file: the handed one is linked, not copied.
			path := filepath.Join(directory, "module")
			return errors.Join(os.Remove(path), os.WriteFile(path, []byte("other"), 0644))
		}),
		client("client", "library", "module", func(context.Context) error { return nil }))
	if err == nil || !strings.Contains(err.Error(), "handed on module") {
		t.Fatalf("returned another module: %v", err)
	}
	states(t, p, map[string]string{"library": StateFailed, "client": StateBlocked})
}
