package main

import (
	"context"
	"encoding/json"
	"fmt"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cijobs"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/selftest"
)

// ownTests is how Collider's own tests stand on one system at this revision.
type ownTests struct {
	system string
	// gate is the check that runs them.
	gate string
	// keys are the packages the system answers for, each under this
	// revision's key.
	keys map[string]string
	// outstanding are those that record, the manifest of what protected main
	// last recorded there, does not cover. record is empty without one.
	outstanding []string
	record      string
}

// ownTests derives the key of every package of Collider's tests that a
// system other than Linux answers for, and asks the store which passed.
func (hosted *hostedRun) ownTests(ctx context.Context) ([]ownTests, error) {
	var standing []ownTests
	for _, host := range selftest.Roles() {
		tests := ownTests{system: cirun.System(host), gate: cirun.CheckJob(host)}
		var err error
		if tests.keys, err = selftest.Keys(ctx, hosted.options.Workspace, host); err != nil {
			return nil, fmt.Errorf("select Collider's tests on %s: %w", tests.system, err)
		}
		listing, descriptor, found, err := hosted.options.Verifier.Tested(ctx, hosted.options.Repository, tests.system)
		if err != nil {
			return nil, fmt.Errorf("read which of Collider's tests passed on %s: %w", tests.system, err)
		}
		passed := map[string]string{}
		if found {
			if err := json.Unmarshal(listing, &passed); err != nil {
				return nil, fmt.Errorf("read which of Collider's tests passed on %s: %w", tests.system, err)
			}
			tests.record = descriptor.Digest.String()
		}
		tests.outstanding = selftest.Outstanding(tests.keys, passed)
		standing = append(standing, tests)
	}
	return standing, nil
}

// tested records that every package a system answers for passed there at
// revision, under its key.
func (r *recorder) tested(ctx context.Context, revision string, tests ownTests) error {
	listing, err := json.Marshal(tests.keys)
	if err != nil {
		return err
	}
	if _, err := product.MarkTested(ctx, r.repository, tests.system, revision, listing, r.sign(ctx)); err != nil {
		return fmt.Errorf("record that Collider's tests passed on %s: %w", tests.system, err)
	}
	return nil
}

// plannedTests is what each system has to run, by system, with how many
// packages it answers for.
func plannedTests(standing []ownTests) (map[string]cijobs.Tests, map[string]int) {
	planned, selected := map[string]cijobs.Tests{}, map[string]int{}
	for _, tests := range standing {
		planned[tests.system] = cijobs.NewTests(tests.outstanding, selftest.Skipped(), selftest.Checkout)
		selected[tests.system] = len(tests.keys)
	}
	return planned, selected
}
