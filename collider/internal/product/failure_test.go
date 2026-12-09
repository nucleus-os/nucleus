package product

import (
	"context"
	"strings"
	"testing"

	"oras.land/oras-go/v2/content/memory"
)

// A failure is visible to the run attempt that recorded it, for its key only.
func TestFailureRecordsAreScopedToTheirRunAttempt(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	key := strings.Repeat("ab", 32)
	if err := MarkFailed(ctx, store, "42-1", key, "skia.prebuilt.linux-x86_64: exit status 1"); err != nil {
		t.Fatal(err)
	}
	reason, failed, err := Failed(ctx, store, "42-1", key)
	if err != nil || !failed || reason != "skia.prebuilt.linux-x86_64: exit status 1" {
		t.Fatalf("got %q %v %v", reason, failed, err)
	}
	for _, other := range [][2]string{{"42-2", key}, {"42-1", strings.Repeat("cd", 32)}} {
		if _, failed, err := Failed(ctx, store, other[0], other[1]); err != nil || failed {
			t.Fatalf("%v saw another attempt's failure: %v %v", other, failed, err)
		}
	}
	if err := MarkFailed(ctx, store, "42; rm", key, ""); err == nil {
		t.Fatal("accepted a malformed run attempt")
	}
}
