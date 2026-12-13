package execution

import (
	"context"
	"errors"
	"testing"
	"testing/synctest"
)

func TestAdmission(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		a := &admission{available: 2}
		release, err := a.acquire(t.Context(), true, 0)
		if err != nil {
			t.Fatal(err)
		}
		second, err := a.acquire(t.Context(), false, 0)
		if err != nil {
			t.Fatal(err)
		}
		type grant struct {
			name    string
			release func()
		}
		started := make(chan grant, 20)
		queue := func(ctx context.Context, name string, heavy bool, priority int) {
			go func() {
				release, err := a.acquire(ctx, heavy, priority)
				if err == nil {
					started <- grant{name, release}
				} else if !errors.Is(err, context.Canceled) {
					t.Error(err)
				}
			}()
			synctest.Wait()
		}
		queue(t.Context(), "heavy", true, 10)
		queue(t.Context(), "leaf", false, 0)
		ctx, cancel := context.WithCancel(t.Context())
		queue(ctx, "cancel", false, 100)
		cancel()
		synctest.Wait()
		for range 8 {
			queue(t.Context(), "chain", false, 5)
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
