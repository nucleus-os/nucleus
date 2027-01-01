package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cijobs"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
)

// The runs of protected main that say what stands behind a release: a push
// that tested the revision, and the dispatch that qualifies what it tested.
// Each has its own workflow, and neither can be a pull request, a sweep or a
// delivery.
type protectedRun struct{ workflow, event string }

var (
	testingPush        = protectedRun{"ci.yml", "push"}
	qualifyingDispatch = protectedRun{"qualify.yml", "workflow_dispatch"}
)

// require fails in any other run. A run is tied to the main commit Actions
// resolved at its start.
func (run protectedRun) require() error {
	const repository = "bitmeadowhq/bitmeadow"
	if os.Getenv("GITHUB_REPOSITORY") != repository || os.Getenv("GITHUB_REF") != "refs/heads/main" ||
		os.Getenv("GITHUB_WORKFLOW_REF") != repository+"/.github/workflows/"+run.workflow+"@refs/heads/main" ||
		os.Getenv("GITHUB_EVENT_NAME") != run.event || !commitName.MatchString(os.Getenv("GITHUB_SHA")) {
		return fmt.Errorf("requires %s on protected main (%s)", run.workflow, run.event)
	}
	return nil
}

func (s storeRecords) Tested(revision string) (*cijobs.Candidate, string, error) {
	data, descriptor, found, err := s.verifier.Candidate(s.ctx, s.repository, revision)
	return decoded[cijobs.Candidate]("candidate "+revision, data, descriptor, found, err)
}

func (h *hostedRun) evidence(records map[string]string) func(string) (cijobs.Evidence, bool) {
	keys := map[string]string{}
	for _, result := range h.results {
		if !result.Local {
			keys[result.Task] = result.Key
		}
	}
	return func(name string) (cijobs.Evidence, bool) {
		verified, found := h.session.Stored(name)
		if !found || keys[name] == "" || verified.TaskKey != keys[name] {
			return cijobs.Evidence{}, false
		}
		outputs := make(map[string]string, len(verified.Outputs))
		for slot, output := range verified.Outputs {
			outputs[slot] = output.Digest.String()
		}
		return cijobs.Evidence{
			Task: name, Key: keys[name], Product: verified.Manifest.Digest.String(),
			Outputs: outputs, Reproduction: records[name],
		}, true
	}
}

// Read both records again at close. Neither a new push nor a later attempt
// may silently change what the reproduction runners compared.
func (h *hostedRun) candidate(ctx context.Context, digest string, releases []cijobs.Release, records map[string]string) (map[string]cijobs.Qualification, error) {
	if err := qualifyingDispatch.require(); err != nil {
		return nil, err
	}
	revision := os.Getenv("GITHUB_SHA")
	store := storeRecords{ctx: ctx, verifier: h.options.Verifier, repository: h.options.Repository}
	candidate, current, err := store.Tested(revision)
	if err != nil {
		return nil, err
	}
	if candidate == nil || !digestName.MatchString(digest) || current != digest {
		return nil, fmt.Errorf("no matching protected candidate %s at %s", digest, revision)
	}
	stage := product.Stage{Run: candidate.Run, Attempt: candidate.Attempt, Stage: product.Closed}
	_, closed, manifest, found, err := store.verifier.Inventory(ctx, store.repository, stage)
	if err != nil {
		return nil, err
	}
	if !found || closed.Revision != revision {
		return nil, fmt.Errorf("missing closed inventory at %s", revision)
	}
	return candidate.Validate(time.Now(), revision, manifest.Digest.String(), releases, h.evidence(records))
}

func (r *recorder) candidate(ctx context.Context, decided judged) (string, error) {
	c := cijobs.Candidate{
		Revision: decided.Revision, Run: decided.Run, Attempt: decided.Attempt,
		Inventory: decided.Inventory, Verdicts: decided.Verdicts,
		Expires: time.Now().UTC().Add(14 * 24 * time.Hour),
	}
	data, err := json.Marshal(c)
	if err != nil {
		return "", err
	}
	manifest, err := product.MarkCandidate(ctx, r.repository, c.Revision, data, r.sign(ctx))
	if err != nil {
		return "", err
	}
	return manifest.Digest.String(), nil
}
