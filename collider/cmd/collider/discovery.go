package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strconv"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkcandidate"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

// discovery writes to path the index of exactly the packages a verdict
// accepted. record is the one SwiftPM resolved the release of that digest
// with, so no index names a release that does not resolve.
func discovery(path, digest string, record sdkformat.Record, v judged) error {
	attempt, err := strconv.Atoi(os.Getenv("GITHUB_RUN_ATTEMPT"))
	if err != nil {
		return err
	}
	if strconv.FormatInt(v.Run, 10) != os.Getenv("GITHUB_RUN_ID") || v.Revision != os.Getenv("GITHUB_SHA") {
		return fmt.Errorf("verdict belongs to another run")
	}
	index := sdkcandidate.Index{Format: sdkcandidate.Format, Swift: sdkcandidate.Swift, Repository: os.Getenv("GITHUB_REPOSITORY"), Workflow: sdkcandidate.Workflow,
		Event: os.Getenv("GITHUB_EVENT_NAME"), Run: v.Run, Attempt: attempt, VerdictAttempt: v.Attempt, Revision: v.Revision,
		Proof: v.Candidate, Assembly: digest, Expires: time.Now().UTC().Add(14 * 24 * time.Hour), Targets: map[string]sdkcandidate.Target{}}
	if index.Event == "pull_request" {
		data, err := os.ReadFile(os.Getenv("GITHUB_EVENT_PATH"))
		if err != nil {
			return err
		}
		var event struct {
			Number int
			PR     struct{ Head, Base struct{ SHA string } } `json:"pull_request"`
		}
		if err := json.Unmarshal(data, &event); err != nil {
			return err
		}
		index.PR, index.Head, index.Base = event.Number, event.PR.Head.SHA, event.PR.Base.SHA
	}
	for _, p := range catalog.Platforms {
		for _, verdict := range v.Verdicts {
			if verdict.Release != p.Package {
				continue
			}
			target := sdkcandidate.Target{Standing: verdict.Standing}
			if q := verdict.Qualification; q != nil {
				target.Key, target.Digest = q.PackageKey(), q.Package()
				for _, input := range q.Inputs {
					if input.Task == p.Package {
						target.Product = input.Product
					}
				}
				for _, a := range record.Assets {
					if a.Platform == p.Title {
						target.Assets = append(target.Assets, a)
					}
				}
			}
			index.Targets[p.Name] = target
		}
	}
	if err := index.Validate(time.Now()); err != nil {
		return err
	}
	data, err := json.MarshalIndent(index, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, data, 0644)
}
