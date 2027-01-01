package product

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
	"oras.land/oras-go/v2/content/memory"
)

// tagged signs as the notary for whichever tag carries the record.
func (n *notary) tagged(_ string, d digest.Digest) ([]byte, error) { return n.sign(d) }

// A qualification is read back whole by the release and the revision it was
// written for, and by no other: another release, another revision and a
// reader that does not trust the signer all find nothing.
func TestAQualificationCoversExactlyItsReleaseAndRevision(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	n := &notary{proven: map[string]bool{}}
	revision, later := strings.Repeat("a", 40), strings.Repeat("b", 40)
	evidence := []byte(`{"release":"sdk.package.linux"}`)

	tested, err := MarkCandidate(ctx, store, revision, evidence, n.tagged)
	if err != nil {
		t.Fatal(err)
	}
	if data, got, ok, err := candidate(ctx, store, revision, n.accepts); err != nil || !ok || got.Digest != tested.Digest || string(data) != string(evidence) {
		t.Fatalf("candidate %s: %v, %v", got.Digest, ok, err)
	}
	if _, _, ok, err := candidate(ctx, store, later, n.accepts); err != nil || ok {
		t.Fatalf("candidate followed another revision: %v, %v", ok, err)
	}
	if err := store.Tag(ctx, tested, "qualified-sdk.package.linux-"+revision); err != nil {
		t.Fatal(err)
	}

	if _, _, found, err := Qualified(ctx, store, "sdk.package.linux", revision, n.accepts); err != nil || found {
		t.Fatalf("an empty store qualifies a release: %t, %v", found, err)
	}
	written, err := MarkQualified(ctx, store, "sdk.package.linux", revision, evidence, n.tagged)
	if err != nil {
		t.Fatal(err)
	}
	read, descriptor, found, err := Qualified(ctx, store, "sdk.package.linux", revision, n.accepts)
	if err != nil || !found || string(read) != string(evidence) || descriptor.Digest != written.Digest {
		t.Fatalf("the qualification reads as %q in %s, want %q in %s: %t, %v", read, descriptor.Digest, evidence, written.Digest, found, err)
	}
	for name, lookup := range map[string][2]string{
		"another release":  {"sdk.package.macos", revision},
		"another revision": {"sdk.package.linux", later},
	} {
		if _, _, found, err := Qualified(ctx, store, lookup[0], lookup[1], n.accepts); err != nil || found {
			t.Errorf("the record qualifies %s: %t, %v", name, found, err)
		}
	}
	// Evidence signed by anyone but protected main, as a pull request's
	// would be, qualifies nothing.
	stranger := &notary{proven: map[string]bool{}}
	if _, _, found, err := Qualified(ctx, store, "sdk.package.linux", revision, stranger.accepts); err != nil || found {
		t.Fatalf("an unaccepted proof qualifies: %t, %v", found, err)
	}
	// A later attempt states the qualification anew, and the tag follows.
	rewritten, err := MarkQualified(ctx, store, "sdk.package.linux", revision, []byte(`{"attempt":2}`), n.tagged)
	if err != nil {
		t.Fatal(err)
	}
	if read, descriptor, found, err = Qualified(ctx, store, "sdk.package.linux", revision, n.accepts); err != nil || !found ||
		string(read) != `{"attempt":2}` || descriptor.Digest != rewritten.Digest {
		t.Fatalf("the rewritten qualification reads as %q: %t, %v", read, found, err)
	}
	for _, invalid := range [][2]string{{"SDK Release", revision}, {"sdk.release", "main"}, {"", revision}} {
		if _, err := MarkQualified(ctx, store, invalid[0], invalid[1], evidence, n.tagged); err == nil {
			t.Errorf("%q at %q was recorded", invalid[0], invalid[1])
		}
		if _, _, _, err := Qualified(ctx, store, invalid[0], invalid[1], n.accepts); err == nil {
			t.Errorf("%q at %q was looked up", invalid[0], invalid[1])
		}
	}
}

// What the tag holds must be the canonical signed record of this release at
// this revision with the evidence it describes: a record moved from another
// release, changed evidence, a record of another kind and an unsigned one
// qualify nothing.
func TestAChangedOrBorrowedQualificationQualifiesNothing(t *testing.T) {
	ctx := context.Background()
	n := &notary{proven: map[string]bool{}}
	revision := strings.Repeat("a", 40)
	evidence := []byte(`{"checks":["one"]}`)
	tag, err := qualificationTag("sdk.package.linux", revision)
	if err != nil {
		t.Fatal(err)
	}
	stated := qualification("sdk.package.linux", revision, detailed(qualificationMedia, evidence))
	unsigned, err := stated.encode(nil)
	if err != nil {
		t.Fatal(err)
	}
	proof, err := n.sign(digest.FromBytes(unsigned))
	if err != nil {
		t.Fatal(err)
	}
	signed, err := stated.encode(proof)
	if err != nil {
		t.Fatal(err)
	}
	// tagged puts data under the tag in a store that holds the evidence.
	tagged := func(data []byte, held []byte) *memory.Store {
		t.Helper()
		store := memory.New()
		if _, err := pushBytes(ctx, store, oci.MediaTypeEmptyJSON, []byte("{}")); err != nil {
			t.Fatal(err)
		}
		if _, err := pushBytes(ctx, store, qualificationMedia, held); err != nil {
			t.Fatal(err)
		}
		if _, err := oras.TagBytes(ctx, store, oci.MediaTypeImageManifest, data, tag); err != nil {
			t.Fatal(err)
		}
		return store
	}
	if _, _, found, err := Qualified(ctx, tagged(signed, evidence), "sdk.package.linux", revision, n.accepts); err != nil || !found {
		t.Fatalf("the canonical record does not qualify: %t, %v", found, err)
	}
	for name, mutate := range map[string]func(*oci.Manifest){
		"no proof":         func(m *oci.Manifest) { delete(m.Annotations, bundleAnnotation) },
		"another type":     func(m *oci.Manifest) { m.ArtifactType = inventoryType },
		"another release":  func(m *oci.Manifest) { m.Annotations[releaseAnnotation] = "sdk.release" },
		"another revision": func(m *oci.Manifest) { m.Annotations[revisionAnnotation] = strings.Repeat("b", 40) },
		"another note":     func(m *oci.Manifest) { m.Annotations["cloud.bitmeadow.extra"] = "1" },
		"no evidence":      func(m *oci.Manifest) { m.Layers = []oci.Descriptor{} },
		"other evidence": func(m *oci.Manifest) {
			m.Layers[0] = *detailed(qualificationMedia, []byte(`{"checks":[]}`))
		},
	} {
		var manifest oci.Manifest
		if err := json.Unmarshal(signed, &manifest); err != nil {
			t.Fatal(err)
		}
		mutate(&manifest)
		data, err := json.Marshal(manifest)
		if err != nil {
			t.Fatal(err)
		}
		held := evidence
		if name == "other evidence" {
			held = []byte(`{"checks":[]}`)
		}
		if _, _, found, err := Qualified(ctx, tagged(data, held), "sdk.package.linux", revision, n.accepts); err != nil || found {
			t.Errorf("a record with %s qualifies: %t, %v", name, found, err)
		}
	}
	// The record another release earned, moved under this release's tag.
	other := qualification("sdk.release", revision, detailed(qualificationMedia, evidence))
	otherUnsigned, err := other.encode(nil)
	if err != nil {
		t.Fatal(err)
	}
	otherProof, err := n.sign(digest.FromBytes(otherUnsigned))
	if err != nil {
		t.Fatal(err)
	}
	borrowed, err := other.encode(otherProof)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, found, err := Qualified(ctx, tagged(borrowed, evidence), "sdk.package.linux", revision, n.accepts); err != nil || found {
		t.Fatalf("another release's record qualifies this one: %t, %v", found, err)
	}
}

// Each stage of an attempt has its own inventory. An attempt whose plan was
// recorded and whose close was not reads as opened and nothing more, which
// is how an interrupted attempt is told from a finished one.
func TestAnInventoryBelongsToOneStageOfOneAttempt(t *testing.T) {
	ctx := context.Background()
	store := memory.New()
	n := &notary{proven: map[string]bool{}}
	revision := strings.Repeat("c", 40)
	opened := Stage{Revision: revision, Run: 71, Attempt: 2, Stage: Opened}
	planned := []byte(`{"tasks":["planned"]}`)

	written, err := MarkInventory(ctx, store, opened, planned, n.tagged)
	if err != nil {
		t.Fatal(err)
	}
	// A reader names the run, the attempt and the stage; the record supplies
	// the revision.
	listing, stage, descriptor, found, err := Inventory(ctx, store, Stage{Run: 71, Attempt: 2, Stage: Opened}, n.accepts)
	if err != nil || !found || string(listing) != string(planned) || stage != opened || descriptor.Digest != written.Digest {
		t.Fatalf("the opened inventory reads as %q of %+v: %t, %v", listing, stage, found, err)
	}
	for name, other := range map[string]Stage{
		"its close":         {Run: 71, Attempt: 2, Stage: Closed},
		"its sweep":         {Run: 71, Attempt: 2, Stage: Swept},
		"another attempt":   {Run: 71, Attempt: 1, Stage: Opened},
		"another run":       {Run: 72, Attempt: 2, Stage: Opened},
		"an unsigned stage": {Run: 71, Attempt: 2, Stage: Opened},
	} {
		check := n.accepts
		if name == "an unsigned stage" {
			check = (&notary{proven: map[string]bool{}}).accepts
		}
		if _, _, _, found, err := Inventory(ctx, store, other, check); err != nil || found {
			t.Errorf("the opened inventory serves as %s: %t, %v", name, found, err)
		}
	}
	closed := Stage{Revision: revision, Run: 71, Attempt: 2, Stage: Closed}
	if _, err := MarkInventory(ctx, store, closed, []byte(`{"tasks":["resolved"]}`), n.tagged); err != nil {
		t.Fatal(err)
	}
	if listing, stage, _, found, err = Inventory(ctx, store, Stage{Run: 71, Attempt: 2, Stage: Closed}, n.accepts); err != nil || !found ||
		string(listing) != `{"tasks":["resolved"]}` || stage != closed {
		t.Fatalf("the closed inventory reads as %q of %+v: %t, %v", listing, stage, found, err)
	}
	if listing, _, _, found, err = Inventory(ctx, store, Stage{Run: 71, Attempt: 2, Stage: Opened}, n.accepts); err != nil || !found || string(listing) != string(planned) {
		t.Fatalf("closing the attempt changed its opened inventory: %q, %t, %v", listing, found, err)
	}
	for name, invalid := range map[string]Stage{
		"no run":           {Revision: revision, Attempt: 1, Stage: Opened},
		"no attempt":       {Revision: revision, Run: 71, Stage: Opened},
		"an unknown stage": {Revision: revision, Run: 71, Attempt: 1, Stage: "paused"},
		"no revision":      {Run: 71, Attempt: 1, Stage: Opened},
	} {
		if _, err := MarkInventory(ctx, store, invalid, planned, n.tagged); err == nil {
			t.Errorf("an inventory with %s was recorded", name)
		}
	}
	// A record whose detail the store lost is an error, never an empty listing.
	lost := memory.New()
	if _, err := pushBytes(ctx, lost, oci.MediaTypeEmptyJSON, []byte("{}")); err != nil {
		t.Fatal(err)
	}
	stated := opened.record(detailed(inventoryMedia, planned))
	unsigned, err := stated.encode(nil)
	if err != nil {
		t.Fatal(err)
	}
	proof, err := n.sign(digest.FromBytes(unsigned))
	if err != nil {
		t.Fatal(err)
	}
	data, err := stated.encode(proof)
	if err != nil {
		t.Fatal(err)
	}
	tag, err := opened.tag()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := oras.TagBytes(ctx, lost, oci.MediaTypeImageManifest, data, tag); err != nil {
		t.Fatal(err)
	}
	if _, _, _, found, err := Inventory(ctx, lost, Stage{Run: 71, Attempt: 2, Stage: Opened}, n.accepts); err == nil {
		t.Fatalf("an inventory without its listing reads as found=%t", found)
	}
}
