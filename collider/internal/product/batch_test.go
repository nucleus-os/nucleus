package product

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"testing"
	"testing/synctest"
	"time"

	digest "github.com/opencontainers/go-digest"
	"github.com/sigstore/sigstore-go/pkg/testing/ca"
	"github.com/sigstore/sigstore-go/pkg/verify"
	"oras.land/oras-go/v2/registry/remote"
)

func TestProofCoversOnlyNamedManifestDigests(t *testing.T) {
	authority, err := ca.NewVirtualSigstore()
	if err != nil {
		t.Fatal(err)
	}
	trust, err := verify.NewVerifier(authority, verify.WithObserverTimestamps(1), verify.WithTransparencyLog(1))
	if err != nil {
		t.Fatal(err)
	}
	const issuer = "https://issuer.example"
	const identity = "build@example.org"
	who, err := verify.NewShortCertificateIdentity(issuer, "", identity, "")
	if err != nil {
		t.Fatal(err)
	}
	verifier := Verifier{sigstore: trust, identity: who}
	built := &Signer{job: job{server: "https://github.com", repository: "example/build", runID: "7", attempt: "2"}}
	statement, err := built.statement([]proofSubject{
		{"first", digest.FromString("one")},
		{"second", digest.FromString("two")},
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, signer := range []string{identity, "other@example.org"} {
		proof, err := authority.Attest(signer, issuer, statement)
		if err != nil {
			t.Fatal(err)
		}
		for _, manifest := range []string{"one", "two", "unrelated"} {
			sum := sha256.Sum256([]byte(manifest))
			invocation, err := verifier.accepts(proof, sum[:])
			if (err == nil) != (signer == identity && manifest != "unrelated") {
				t.Errorf("%s signing %s: %v", signer, manifest, err)
			}
			// An accepted proof names the run attempt that signed it, and a
			// rejected one names nothing.
			if want := "https://github.com/example/build/actions/runs/7/attempts/2"; (invocation == want) != (err == nil) {
				t.Errorf("%s signing %s: invocation %q", signer, manifest, invocation)
			}
		}
	}
}

func TestManifestBatches(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var signer Signer
		repo := &remote.Repository{}
		hold := make(chan struct{})
		rejected := errors.New("proof refused")
		signed := make(chan []proofSubject, 4)
		sign := func(ctx context.Context, target *remote.Repository, products []proofSubject) ([]byte, error) {
			if target != repo {
				t.Error("wrong repository")
			}
			signed <- products
			if products[0].name == "0" {
				<-hold
				return []byte{}, nil
			}
			return []byte{}, rejected
		}
		start := time.Now()
		run := func(i int, ctx context.Context) <-chan error {
			result := make(chan error, 1)
			name := fmt.Sprint(i)
			go func() {
				_, err := signer.proofs.stage(ctx, repo, proofSubject{name, digest.FromString(name)}, sign)
				result <- err
			}()
			synctest.Wait()
			return result
		}
		first := run(0, t.Context())
		if products := <-signed; len(products) != 1 || time.Since(start) != 0 {
			t.Fatal("first manifest waited")
		}
		var waiting []<-chan error
		for i := 1; i <= batchLimit; i++ {
			waiting = append(waiting, run(i, t.Context()))
		}
		full := <-signed
		if len(full) != batchLimit || time.Since(start) != 0 {
			t.Fatal("full batch waited")
		}
		for _, result := range waiting {
			if !errors.Is(<-result, rejected) {
				t.Fatal("lost signing error")
			}
		}
		data, err := signer.statement(full)
		if err != nil {
			t.Fatal(err)
		}
		var statement struct {
			Subject []struct {
				Name   string
				Digest map[string]string
			}
		}
		if err := json.Unmarshal(data, &statement); err != nil || len(statement.Subject) != batchLimit {
			t.Fatalf("invalid statement: %v", err)
		}
		for i, product := range statement.Subject {
			if product.Name != fmt.Sprint(i+1) || product.Digest["sha256"] != digest.FromString(product.Name).Encoded() {
				t.Errorf("wrong subject %v", product)
			}
		}
		close(hold)
		if err := <-first; err != nil {
			t.Fatal(err)
		}
	})
}

func TestProofWaitBoundAndCancellation(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var q proofQueue
		hold := make(chan struct{})
		sign := func(ctx context.Context, _ *remote.Repository, products []proofSubject) ([]byte, error) {
			if len(products) != 1 {
				t.Error("cancelled subject remained in batch")
			}
			if products[0].name == "first" {
				<-hold
			}
			return []byte{}, nil
		}
		defer close(hold)
		go q.stage(t.Context(), nil, proofSubject{name: "first"}, sign)
		synctest.Wait()
		cancelled, cancel := context.WithCancel(t.Context())
		go func() {
			time.Sleep(time.Second)
			cancel()
		}()
		start := time.Now()
		go func() {
			if _, err := q.stage(t.Context(), nil, proofSubject{name: "next"}, sign); err != nil {
				t.Error(err)
			}
		}()
		synctest.Wait()
		if _, err := q.stage(cancelled, nil, proofSubject{name: "cancel"}, sign); !errors.Is(err, context.Canceled) {
			t.Fatal(err)
		}
		if time.Since(start) != time.Second {
			t.Fatal("cancellation blocked")
		}
		time.Sleep(time.Second)
		synctest.Wait()
		if q.last != nil {
			t.Fatal("signing depended on a stalled predecessor")
		}
	})
}
