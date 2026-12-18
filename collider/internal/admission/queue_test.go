package admission

import (
	"context"
	"errors"
	"testing"
	"testing/synctest"
)

func TestAdmission(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		a := New(2, 7)
		release, err := a.Acquire(t.Context(), Heavy, 0)
		if err != nil {
			t.Fatal(err)
		}
		second, err := a.Acquire(t.Context(), Shared, 0)
		if err != nil {
			t.Fatal(err)
		}
		type grant struct {
			name    string
			release func()
		}
		started := make(chan grant, 20)
		queue := func(ctx context.Context, name string, share Share, priority int) {
			go func() {
				release, err := a.Acquire(ctx, share, priority)
				if err == nil {
					started <- grant{name, release}
				} else if !errors.Is(err, context.Canceled) {
					t.Error(err)
				}
			}()
			synctest.Wait()
		}
		queue(t.Context(), "heavy", Heavy, 10)
		queue(t.Context(), "leaf", Shared, 0)
		ctx, cancel := context.WithCancel(t.Context())
		queue(ctx, "cancel", Shared, 100)
		cancel()
		synctest.Wait()
		for range 8 {
			queue(t.Context(), "chain", Shared, 5)
		}
		second()
		for i := range 9 {
			g := <-started
			if (i == 7 && g.name != "leaf") || (i != 7 && g.name != "chain") {
				t.Errorf("admission %d: %s", i, g.name)
			}
			g.release()
		}
		release()
		g := <-started
		if g.name != "heavy" {
			t.Errorf("last: %s", g.name)
		}
		g.release()
		synctest.Wait()
		if a.available != 2 || a.heavy || len(a.waiting) != 0 {
			t.Fatal("lost admission capacity")
		}
	})
}

// Work that runs alone starts once what is running has ended, holds back
// everything that arrives meanwhile, whatever its priority, and returns the
// whole queue. One that stops waiting holds nothing back.
func TestWorkThatRunsAloneSharesTheQueueWithNothing(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		a := New(3, 7)
		var running, alone int
		type grant struct {
			name    string
			release func()
		}
		started := make(chan grant, 8)
		queue := func(ctx context.Context, name string, share Share, priority int) {
			go func() {
				release, err := a.Acquire(ctx, share, priority)
				if errors.Is(err, context.Canceled) {
					return
				}
				if err != nil {
					t.Error(err)
					return
				}
				a.mu.Lock()
				running++
				if share == Alone {
					alone++
				}
				if alone > 0 && running != 1 {
					t.Errorf("%s started beside work that runs alone", name)
				}
				a.mu.Unlock()
				started <- grant{name, func() {
					a.mu.Lock()
					running--
					if share == Alone {
						alone--
					}
					a.mu.Unlock()
					release()
				}}
			}()
			synctest.Wait()
		}
		next := func(want string) grant {
			t.Helper()
			synctest.Wait()
			select {
			case g := <-started:
				if g.name != want {
					t.Fatalf("%s started, want %s", g.name, want)
				}
				return g
			default:
				t.Fatalf("%s did not start", want)
				return grant{}
			}
		}
		idle := func(why string) {
			t.Helper()
			synctest.Wait()
			select {
			case g := <-started:
				t.Fatalf("%s started %s", g.name, why)
			default:
			}
		}

		queue(t.Context(), "compile", Shared, 0)
		compile := next("compile")
		queue(t.Context(), "build", Heavy, 0)
		build := next("build")

		// A free slot remains, and nothing takes it past the measurement.
		queue(t.Context(), "measure", Alone, 0)
		queue(t.Context(), "urgent", Shared, 100)
		idle("while a measurement waited")
		compile.release()
		idle("while a build still ran beside the measurement")
		build.release()
		measure := next("measure")

		queue(t.Context(), "second", Alone, 0)
		idle("beside a measurement")
		measure.release()
		second := next("second")
		second.release()
		next("urgent").release()

		// A measurement that gives up frees what waited behind it.
		holder := func() grant { queue(t.Context(), "holder", Shared, 0); return next("holder") }()
		ctx, cancel := context.WithCancel(t.Context())
		queue(ctx, "abandoned", Alone, 0)
		queue(t.Context(), "behind", Shared, 0)
		idle("behind a waiting measurement")
		cancel()
		next("behind").release()
		holder.release()
		synctest.Wait()
		if a.available != 3 || a.heavy || len(a.waiting) != 0 {
			t.Fatal("lost admission capacity")
		}
	})
}
