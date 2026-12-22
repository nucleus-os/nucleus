package product

import (
	"context"
	"testing"

	"oras.land/oras-go/v2/content/memory"
)

// A promotion is read back by the version it names and by nothing else: not
// another version, another release, nor a proof a stranger signed.
func TestAPromotionCoversExactlyItsVersion(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	n := &notary{proven: map[string]bool{}}

	if _, _, found, err := Promoted(ctx, store, "sdk.release", "0.29.0", n.accepts); err != nil || found {
		t.Fatalf("an empty store promotes a version: %t, %v", found, err)
	}
	evidence := []byte(`{"tag":"0.29.0"}`)
	written, err := MarkPromoted(ctx, store, "sdk.release", "0.29.0", evidence, n.tagged)
	if err != nil {
		t.Fatal(err)
	}
	read, descriptor, found, err := Promoted(ctx, store, "sdk.release", "0.29.0", n.accepts)
	if err != nil || !found || string(read) != string(evidence) || descriptor.Digest != written.Digest {
		t.Fatalf("the promotion reads as %q: %t, %v", read, found, err)
	}
	for name, lookup := range map[string][2]string{
		"another version": {"sdk.release", "0.30.0"},
		"another release": {"sdk.package.linux", "0.29.0"},
	} {
		if _, _, found, err := Promoted(ctx, store, lookup[0], lookup[1], n.accepts); err != nil || found {
			t.Errorf("the record promotes %s: %t, %v", name, found, err)
		}
	}
	stranger := &notary{proven: map[string]bool{}}
	if _, _, found, err := Promoted(ctx, store, "sdk.release", "0.29.0", stranger.accepts); err != nil || found {
		t.Fatalf("an unaccepted proof promotes: %t, %v", found, err)
	}
	for _, bad := range []string{"", "0.29", "v0.29.0", "0.29.0-rc1", "platform/linux-x86_64/a", "0.029.0"} {
		if _, err := MarkPromoted(ctx, store, "sdk.release", bad, evidence, n.tagged); err == nil {
			t.Errorf("a promotion was recorded for the version %q", bad)
		}
	}
}
