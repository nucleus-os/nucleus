package product

import (
	"context"
	"errors"
	"testing"
	"time"
)

// An attached proof the registry still reports missing is waited for; a
// rejected proof, or one that never appears, fails.
func TestAttachedProofsAreAwaitedUntilVisible(t *testing.T) {
	ctx := context.Background()
	calls := 0
	appearing := func() error {
		if calls++; calls < 3 {
			return ErrUnproven
		}
		return nil
	}
	if err := waitVisible(ctx, time.Second, time.Millisecond, appearing); err != nil || calls != 3 {
		t.Fatalf("got %v after %d lookups", err, calls)
	}
	rejected := errors.New("certificate identity mismatch")
	calls = 0
	if err := waitVisible(ctx, time.Second, time.Millisecond, func() error { calls++; return rejected }); !errors.Is(err, rejected) || calls != 1 {
		t.Fatalf("a rejection was retried: %v after %d lookups", err, calls)
	}
	if err := waitVisible(ctx, 20*time.Millisecond, 5*time.Millisecond, func() error { return ErrUnproven }); !errors.Is(err, ErrUnproven) {
		t.Fatalf("waited past the limit: %v", err)
	}
}
