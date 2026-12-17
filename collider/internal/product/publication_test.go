package product

import (
	"context"
	"strings"
	"testing"

	"oras.land/oras-go/v2/content/memory"
)

// A publication and a consumption are read back by the release and the
// package they were written for, and a consumption by its consumer too. No
// record stands in for another: not another package's, another release's,
// another consumer's, the other kind, nor one a stranger signed.
func TestAPublicationCoversExactlyItsReleasePackageAndConsumer(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	n := &notary{proven: map[string]bool{}}
	pkg, other := "sha256:"+strings.Repeat("a", 64), "sha256:"+strings.Repeat("b", 64)

	if _, _, found, err := Published(ctx, store, "sdk.package.linux", pkg, n.accepts); err != nil || found {
		t.Fatalf("an empty store publishes a package: %t, %v", found, err)
	}
	evidence := []byte(`{"commit":"c"}`)
	written, err := MarkPublished(ctx, store, "sdk.package.linux", pkg, evidence, n.tagged)
	if err != nil {
		t.Fatal(err)
	}
	read, descriptor, found, err := Published(ctx, store, "sdk.package.linux", pkg, n.accepts)
	if err != nil || !found || string(read) != string(evidence) || descriptor.Digest != written.Digest {
		t.Fatalf("the publication reads as %q: %t, %v", read, found, err)
	}
	for name, lookup := range map[string][2]string{
		"another release": {"sdk.package.macos", pkg},
		"another package": {"sdk.package.linux", other},
	} {
		if _, _, found, err := Published(ctx, store, lookup[0], lookup[1], n.accepts); err != nil || found {
			t.Errorf("the record publishes %s: %t, %v", name, found, err)
		}
	}
	stranger := &notary{proven: map[string]bool{}}
	if _, _, found, err := Published(ctx, store, "sdk.package.linux", pkg, stranger.accepts); err != nil || found {
		t.Fatalf("an unaccepted proof publishes: %t, %v", found, err)
	}

	// A publication is no consumption, and a consumption belongs to one
	// consumer.
	if _, _, found, err := Consumed(ctx, store, "sdk.package.linux", pkg, "linux-x86_64", n.accepts); err != nil || found {
		t.Fatalf("a publication reads as a consumption: %t, %v", found, err)
	}
	used := []byte(`{"role":"linux-x86_64"}`)
	if _, err := MarkConsumed(ctx, store, "sdk.package.linux", pkg, "linux-x86_64", used, n.tagged); err != nil {
		t.Fatal(err)
	}
	if read, _, found, err := Consumed(ctx, store, "sdk.package.linux", pkg, "linux-x86_64", n.accepts); err != nil || !found || string(read) != string(used) {
		t.Fatalf("the consumption reads as %q: %t, %v", read, found, err)
	}
	if _, _, found, err := Consumed(ctx, store, "sdk.package.linux", pkg, "macos-arm64", n.accepts); err != nil || found {
		t.Fatalf("one consumer's record serves another: %t, %v", found, err)
	}
	if read, _, found, err := Published(ctx, store, "sdk.package.linux", pkg, n.accepts); err != nil || !found || string(read) != string(evidence) {
		t.Fatalf("a consumption disturbed the publication: %q, %t, %v", read, found, err)
	}

	// Names that could reach another record's tag are refused.
	for _, bad := range [][3]string{
		{"sdk.package.linux", "sha256:short", "linux-x86_64"},
		{"Bad Release", pkg, "linux-x86_64"},
		{"sdk.package.linux", pkg, "a consumer"},
		{"sdk.package.linux", pkg, ""},
	} {
		if _, err := MarkConsumed(ctx, store, bad[0], bad[1], bad[2], used, n.tagged); err == nil {
			t.Errorf("a consumption was recorded for %q", bad)
		}
	}
}
