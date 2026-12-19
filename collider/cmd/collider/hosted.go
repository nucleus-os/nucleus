package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strconv"
	"time"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2/registry/remote"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// The protected product store.
const productStore = "ghcr.io/nucleus-os/products"

// hostedRun is the plan every hosted command stands on: each hosted task's
// key and what the protected store holds for it, and what the availability
// policy makes of the run.
type hostedRun struct {
	options   plan.Options
	tasks     []task.Task
	session   *plan.Session
	results   []plan.Result
	selection *cijobs.Selection
}

// planHosted plans every task hosted CI runs against the protected store,
// without executing, under the hosted availability policy. A policy the run
// cannot act on exactly stops it before it plans.
func planHosted(ctx context.Context, log io.Writer, trustedRoot string) (*hostedRun, error) {
	hosted := &hostedRun{options: plan.HostedPlan()}
	hosted.options.Workspace = os.Getenv("NUCLEUS_WORKSPACE_ROOT")
	hosted.options.Log = log
	policy, err := cijobs.LoadPolicy(hosted.options.Workspace, catalog.Hosts)
	if err != nil {
		return nil, err
	}
	if hosted.options.Repository, err = productRepository(productStore); err != nil {
		return nil, err
	}
	if hosted.options.Verifier, err = product.NewVerifier(trustedRoot); err != nil {
		return nil, err
	}
	hosted.tasks = catalog.Tasks(framework.Release)
	var names []string
	for _, t := range hosted.tasks {
		if t.Hardware == "" {
			names = append(names, t.Name)
		}
	}
	if hosted.session, err = plan.Run(ctx, hosted.options, hosted.tasks, names); err != nil {
		if hosted.session != nil {
			err = errors.Join(err, hosted.session.Close())
		}
		return nil, err
	}
	hosted.results = hosted.session.Results()
	hosted.selection, err = cijobs.Select(hosted.tasks, hosted.results, cijobs.Availability{Hosts: catalog.Hosts, Policy: policy})
	if err != nil {
		return nil, errors.Join(err, hosted.session.Close())
	}
	return hosted, nil
}

// stored gives the product metadata the plan verified for a task.
func (hosted *hostedRun) stored(name string) (product.Metadata, bool) {
	verified, found := hosted.session.Stored(name)
	return verified.Metadata, found
}

// reproductions asks the store for the reproduction record of each named
// task's stored product, and answers with each record's digest.
func (hosted *hostedRun) reproductions(ctx context.Context, names []string) (map[string]string, error) {
	return reproductions(ctx, names, hosted.stored, func(ctx context.Context, stored product.Metadata) (string, error) {
		record, err := hosted.options.Verifier.Reproduced(ctx, hosted.options.Repository, stored)
		return record.String(), err
	})
}

// inventory lists what the plan resolved in the store, as one stage of the
// attempt this job belongs to.
func (hosted *hostedRun) inventory(attempt hostedAttempt, stage string, records map[string]string) cijobs.Inventory {
	inventory := hosted.selection.Inventory(hosted.results, hosted.session.Stored, records)
	inventory.Revision, inventory.Run, inventory.Attempt = attempt.revision, attempt.run, attempt.attempt
	inventory.Stage, inventory.Observed = stage, time.Now().UTC().Format(time.RFC3339)
	return inventory
}

// A hostedAttempt is the run attempt a hosted job belongs to.
type hostedAttempt struct {
	revision string
	run      int64
	attempt  int
}

// attemptOfJob reads the attempt from the job's environment. what says, for
// the error, what belongs to an attempt.
func attemptOfJob(what string) (hostedAttempt, error) {
	run, err := strconv.ParseInt(os.Getenv("GITHUB_RUN_ID"), 10, 64)
	if err != nil || run <= 0 {
		return hostedAttempt{}, fmt.Errorf("%s belongs to a hosted run: GITHUB_RUN_ID is %q", what, os.Getenv("GITHUB_RUN_ID"))
	}
	attempt, err := strconv.Atoi(os.Getenv("GITHUB_RUN_ATTEMPT"))
	if err != nil || attempt <= 0 {
		return hostedAttempt{}, fmt.Errorf("%s belongs to a run attempt: GITHUB_RUN_ATTEMPT is %q", what, os.Getenv("GITHUB_RUN_ATTEMPT"))
	}
	return hostedAttempt{revision: os.Getenv("GITHUB_SHA"), run: run, attempt: attempt}, nil
}

// A recorder writes signed records beside the products, as the job's
// identity: an inventory, and a release's qualification.
type recorder struct {
	repository *remote.Repository
	signer     *product.Signer
}

// newRecorder prepares writing with the job's registry credentials and
// signing with its OIDC identity. signing is the workflow whose proofs
// verifier must accept for the record: product.NewSigner for verification,
// NewSweepSigner for a sweep and NewDeliverySigner for a delivery.
func newRecorder(verifier *product.Verifier, signing func(*product.Verifier, string) (*product.Signer, error)) (*recorder, error) {
	repository, err := witnessRepository(productStore)
	if err != nil {
		return nil, err
	}
	signer, err := signing(verifier, secrets.identity)
	if err != nil {
		return nil, err
	}
	return &recorder{repository: repository, signer: signer}, nil
}

// sign signs a record's digest for the tag that carries it: a proof names
// what it covers by that tag.
func (r *recorder) sign(ctx context.Context) func(tag string, subject digest.Digest) ([]byte, error) {
	return func(tag string, subject digest.Digest) ([]byte, error) {
		reference := r.repository.Reference
		return r.signer.Sign(ctx, r.repository, reference.Registry+"/"+reference.Repository+":"+tag, subject)
	}
}

// inventory records an inventory as its stage of its attempt.
func (r *recorder) inventory(ctx context.Context, inventory cijobs.Inventory) (oci.Descriptor, error) {
	listing, err := json.Marshal(inventory)
	if err != nil {
		return oci.Descriptor{}, err
	}
	stage := product.Stage{Revision: inventory.Revision, Run: inventory.Run, Attempt: inventory.Attempt, Stage: inventory.Stage}
	descriptor, err := product.MarkInventory(ctx, r.repository, stage, listing, r.sign(ctx))
	if err != nil {
		return oci.Descriptor{}, fmt.Errorf("record the %s inventory: %w", inventory.Stage, err)
	}
	return descriptor, nil
}

// summarize appends a report to the job summary when the job has one, and
// writes it to the command's log either way.
func summarize(log io.Writer, report func(io.Writer)) error {
	if summary := os.Getenv("GITHUB_STEP_SUMMARY"); summary != "" {
		file, err := os.OpenFile(summary, os.O_APPEND|os.O_WRONLY, 0)
		if err != nil {
			return fmt.Errorf("open GITHUB_STEP_SUMMARY: %w", err)
		}
		report(io.MultiWriter(file, log))
		return file.Close()
	}
	report(log)
	return nil
}
