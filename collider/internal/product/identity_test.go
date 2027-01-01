package product

import (
	"context"
	"encoding/json"
	"slices"
	"strings"
	"testing"

	digest "github.com/opencontainers/go-digest"
	"github.com/sigstore/sigstore-go/pkg/testing/ca"
	"github.com/sigstore/sigstore-go/pkg/tlog"
	"google.golang.org/protobuf/encoding/protojson"
	"oras.land/oras-go/v2/content/memory"
)

// workflowProof signs subject as a workflow of this repository does on
// protected main, in the bundle a record carries.
func workflowProof(t *testing.T, authority *ca.VirtualSigstore, workflow string, subject digest.Digest) []byte {
	t.Helper()
	built := &Signer{job: job{server: "https://github.com", repository: "bitmeadowhq/bitmeadow", runID: "7", attempt: "1"}}
	statement, err := built.statement([]proofSubject{{"record", subject}})
	if err != nil {
		t.Fatal(err)
	}
	signed, err := authority.Attest("https://github.com/bitmeadowhq/bitmeadow/.github/workflows/"+workflow+"@refs/heads/main",
		"https://token.actions.githubusercontent.com", statement)
	if err != nil {
		t.Fatal(err)
	}
	holder, err := signed.VerificationContent()
	if err != nil {
		t.Fatal(err)
	}
	content, err := signed.SignatureContent()
	if err != nil {
		t.Fatal(err)
	}
	logged, err := signed.TlogEntries()
	if err != nil {
		t.Fatal(err)
	}
	stamps, err := signed.Timestamps()
	if err != nil {
		t.Fatal(err)
	}
	log, err := authority.RekorLogID()
	if err != nil {
		t.Fatal(err)
	}
	var entries []map[string]any
	for _, entry := range logged {
		data, err := protojson.Marshal(entry.TransparencyLogEntry())
		if err != nil {
			t.Fatal(err)
		}
		var logged map[string]any
		if err := json.Unmarshal(data, &logged); err != nil {
			t.Fatal(err)
		}
		// The test authority leaves out of an entry what a bundle needs of
		// it: its kind, and the log's promise to include it.
		promise, err := authority.RekorSignPayload(tlog.RekorPayload{
			Body: logged["canonicalizedBody"], IntegratedTime: entry.IntegratedTime().Unix(), LogIndex: entry.LogIndex(), LogID: log,
		})
		if err != nil {
			t.Fatal(err)
		}
		logged["kindVersion"] = map[string]string{"kind": "dsse", "version": "0.0.1"}
		logged["inclusionPromise"] = map[string][]byte{"signedEntryTimestamp": promise}
		entries = append(entries, logged)
	}
	var timestamps []map[string][]byte
	for _, stamp := range stamps {
		timestamps = append(timestamps, map[string][]byte{"signedTimestamp": stamp})
	}
	envelope := content.EnvelopeContent().RawEnvelope()
	proof, err := json.Marshal(map[string]any{
		"mediaType": "application/vnd.dev.sigstore.bundle+json;version=0.1",
		"verificationMaterial": map[string]any{
			"x509CertificateChain":      map[string]any{"certificates": []map[string][]byte{{"rawBytes": holder.Certificate().Raw}}},
			"tlogEntries":               entries,
			"timestampVerificationData": map[string]any{"rfc3161Timestamps": timestamps},
		},
		"dsseEnvelope": map[string]any{
			"payload": envelope.Payload, "payloadType": envelope.PayloadType,
			"signatures": []map[string]string{{"sig": envelope.Signatures[0].Sig}},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	return proof
}

// Every workflow of protected main holds a token that signs, and what each
// may say with it is its own: a push cannot record a sweep, a qualification
// cannot offer a candidate, and neither a sweep nor a delivery can qualify
// anything. A push signed qualifications and promotions before those had
// workflows of their own, and what it signed still stands.
func TestEachWorkflowSignsOnlyItsOwnRecords(t *testing.T) {
	const push, qualify, sweep, deliver = "ci.yml", "qualify.yml", "reproduce.yml", "deliver.yml"
	authority, err := ca.NewVirtualSigstore()
	if err != nil {
		t.Fatal(err)
	}
	verifier, err := newVerifier(authority)
	if err != nil {
		t.Fatal(err)
	}
	type tagged = func(string, digest.Digest) ([]byte, error)
	revision, evidence := strings.Repeat("a", 40), []byte(`{}`)
	reproduced := built(strings.Repeat("b", 64), "the tree")
	inventory := func(name string) (func(context.Context, *memory.Store, tagged) error, func(context.Context, *memory.Store) (bool, error)) {
		stage := Stage{Revision: revision, Run: 7, Attempt: 1, Stage: name}
		return func(ctx context.Context, store *memory.Store, sign tagged) error {
				_, err := MarkInventory(ctx, store, stage, evidence, sign)
				return err
			}, func(ctx context.Context, store *memory.Store) (bool, error) {
				_, _, _, found, err := verifier.Inventory(ctx, store, stage)
				return found, err
			}
	}
	type kind struct {
		name    string
		write   func(context.Context, *memory.Store, tagged) error
		read    func(context.Context, *memory.Store) (bool, error)
		signers []string
	}
	kinds := []kind{
		{"candidate", func(ctx context.Context, store *memory.Store, sign tagged) error {
			_, err := MarkCandidate(ctx, store, revision, evidence, sign)
			return err
		}, func(ctx context.Context, store *memory.Store) (bool, error) {
			_, _, found, err := verifier.Candidate(ctx, store, revision)
			return found, err
		}, []string{push}},
		{"reproduction", func(ctx context.Context, store *memory.Store, sign tagged) error {
			return MarkReproduced(ctx, store, reproduced, func(subject digest.Digest) ([]byte, error) { return sign("", subject) })
		}, func(ctx context.Context, store *memory.Store) (bool, error) {
			found, err := verifier.Reproduced(ctx, store, reproduced)
			return found != "", err
		}, []string{push, qualify}},
		{"qualification", func(ctx context.Context, store *memory.Store, sign tagged) error {
			_, err := MarkQualified(ctx, store, "sdk.package.linux", revision, evidence, sign)
			return err
		}, func(ctx context.Context, store *memory.Store) (bool, error) {
			_, _, found, err := verifier.Qualified(ctx, store, "sdk.package.linux", revision)
			return found, err
		}, []string{push, qualify}},
		{"promotion", func(ctx context.Context, store *memory.Store, sign tagged) error {
			_, err := MarkPromoted(ctx, store, "sdk.release", "0.29.0", evidence, sign)
			return err
		}, func(ctx context.Context, store *memory.Store) (bool, error) {
			_, _, found, err := verifier.Promoted(ctx, store, "sdk.release", "0.29.0")
			return found, err
		}, []string{push, deliver}},
	}
	for name, signers := range map[string][]string{Opened: {push}, Closed: {push, qualify}, Swept: {sweep}} {
		write, read := inventory(name)
		kinds = append(kinds, kind{name + " inventory", write, read, signers})
	}
	for _, kind := range kinds {
		for _, workflow := range []string{push, qualify, sweep, deliver, "preview.yml"} {
			store := memory.New()
			if err := kind.write(t.Context(), store, func(_ string, subject digest.Digest) ([]byte, error) {
				return workflowProof(t, authority, workflow, subject), nil
			}); err != nil {
				t.Fatalf("%s writes a %s: %v", workflow, kind.name, err)
			}
			found, err := kind.read(t.Context(), store)
			if want := slices.Contains(kind.signers, workflow); err != nil || found != want {
				t.Errorf("a %s that %s signed is accepted: %t, want %t (%v)", kind.name, workflow, found, want, err)
			}
		}
	}

	// A job signs with what its reader accepts from it now, not with what a
	// reader still accepts from earlier runs.
	subject := digest.FromString("a record")
	for _, workflow := range []string{push, qualify, sweep, deliver} {
		if err := verifier.checkQualificationBundle(workflowProof(t, authority, workflow, subject), subject); (err == nil) != (workflow == qualify) {
			t.Errorf("a qualification job signing as %s: %v", workflow, err)
		}
	}
}
