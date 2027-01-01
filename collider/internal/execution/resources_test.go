package execution

import (
	"context"
	"errors"
	"testing"
	"testing/synctest"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/admission"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

func TestWindowsCompilerBudget(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		limit := capacity(trace.Pressure{
			MemoryAvailableKB: 14 << 20, CheckoutFreeKB: 24 << 20, CacheFreeKB: 13 << 20,
		})
		if limit.Memory != 12<<10 || limit.Scratch != 8<<10 {
			t.Fatal(limit)
		}
		q := admission.New(4, 7, limit)
		acquire := func(ctx context.Context, name string) (func(), error) {
			cost, heavy := windowsCost(name, "compile")
			mode := admission.Shared
			if heavy {
				mode = admission.Heavy
			}
			return q.Acquire(ctx, mode, 0, cost)
		}
		sdk, err := acquire(t.Context(), "framework.BitmeadowUI.sdk.windows-x86_64.compile")
		if err != nil {
			t.Fatal(err)
		}
		queued := make(chan error, 1)
		ctx, cancel := context.WithCancel(t.Context())
		go func() {
			release, err := acquire(ctx, "framework.BitmeadowUI.release.windows-x86_64.compile")
			if err == nil {
				release()
			}
			queued <- err
		}()
		synctest.Wait()
		if len(queued) != 0 {
			t.Fatal("both whole-module compilers admitted")
		}
		small, err := acquire(t.Context(), "framework.WindowsUI.sdk.windows-x86_64.compile")
		if err != nil {
			t.Fatal(err)
		}
		small()
		cancel()
		if err := <-queued; !errors.Is(err, context.Canceled) {
			t.Fatalf("pending compile: %v", err)
		}
		sdk()
		release, err := q.Acquire(t.Context(), admission.Alone, 0, limit)
		if err != nil {
			t.Fatal(err)
		}
		release()
	})
}
