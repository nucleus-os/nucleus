package product

import (
	"context"
	"strings"
	"testing"

	"oras.land/oras-go/v2/content/memory"
)

// What passed on a system is read back whole for that system and for no
// other, by a reader that trusts who signed it, and a later push replaces it.
func TestATestsRecordCoversOneSystem(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	n := &notary{proven: map[string]bool{}}
	revision, later := strings.Repeat("a", 40), strings.Repeat("b", 40)

	if _, _, found, err := Tested(ctx, store, "windows", n.accepts); err != nil || found {
		t.Fatalf("an empty store holds a record: %t, %v", found, err)
	}
	first, err := MarkTested(ctx, store, "windows", revision, []byte(`{"internal/plan":"one"}`), n.tagged)
	if err != nil {
		t.Fatal(err)
	}
	if listing, got, found, err := Tested(ctx, store, "windows", n.accepts); err != nil || !found || got.Digest != first.Digest || string(listing) != `{"internal/plan":"one"}` {
		t.Fatalf("the record reads as %q in %s: %t, %v", listing, got.Digest, found, err)
	}
	if _, _, found, err := Tested(ctx, store, "macos", n.accepts); err != nil || found {
		t.Errorf("a record of Windows stands for the Mac: %t, %v", found, err)
	}
	if _, _, found, err := Tested(ctx, store, "windows", (&notary{proven: map[string]bool{}}).accepts); err != nil || found {
		t.Errorf("a reader that trusts another signer reads it: %t, %v", found, err)
	}
	// The record of one system, copied under another's tag, states nothing.
	if err := store.Tag(ctx, first, "collider-tests-macos"); err != nil {
		t.Fatal(err)
	}
	if _, _, found, err := Tested(ctx, store, "macos", n.accepts); err != nil || found {
		t.Errorf("a copied record stands for the Mac: %t, %v", found, err)
	}
	if _, err := MarkTested(ctx, store, "windows", later, []byte(`{"internal/plan":"two"}`), n.tagged); err != nil {
		t.Fatal(err)
	}
	if listing, _, found, err := Tested(ctx, store, "windows", n.accepts); err != nil || !found || string(listing) != `{"internal/plan":"two"}` {
		t.Errorf("after a later push the record reads as %q: %t, %v", listing, found, err)
	}
	if _, err := MarkTested(ctx, store, "windows/..", revision, nil, n.tagged); err == nil {
		t.Error("a system's name was not checked")
	}
}
