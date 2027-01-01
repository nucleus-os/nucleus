package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"time"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/actionstrace"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/execution"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// localDomain is the trust domain of records read from disk: whoever names a
// directory vouches for what it holds, and nothing read from GitHub shares
// that domain.
const localDomain = "local records"

// storeProducers answers which run attempt built a key from the product
// store, read anonymously and verified as any consumer verifies it. The store
// is opened at the first question, so a comparison with nothing to ask never
// reaches it.
func storeProducers() actionstrace.Producer {
	var verifier *product.Verifier
	return func(ctx context.Context, key string) (string, bool, error) {
		repository, err := productRepository(productStore)
		if err != nil {
			return "", false, err
		}
		if verifier == nil {
			opened, err := product.NewVerifier("")
			if err != nil {
				return "", false, err
			}
			verifier = opened
		}
		invocation, err := verifier.Producer(ctx, repository, key)
		if errors.Is(err, product.ErrMissing) {
			return "", false, nil
		}
		return invocation, err == nil, err
	}
}

// laneReport is a lane comparison with what its hosted readings covered.
type laneReport struct {
	trace.Lanes
	Hosted *actionstrace.History `json:"hosted,omitempty"`
}

// write prints what was read, the lanes, and last what could not be read:
// the lanes are what a reader came for.
func (report laneReport) write(output io.Writer) error {
	if report.Hosted != nil {
		report.Hosted.Write(output)
	}
	if err := report.Lanes.Write(output); err != nil {
		return err
	}
	if report.Hosted != nil {
		report.Hosted.WriteUnavailable(output)
	}
	return nil
}

// GitHub keeps a mebibyte of each step's summary and drops one that is
// larger, so a lane comparison bounds what it writes there: its lanes, and
// the pieces of unavailable evidence it lists after them.
const (
	summaryLimit       = 768 << 10
	summaryUnavailable = 200
)

func (report laneReport) writeMarkdown(output io.Writer) {
	fmt.Fprintln(output, "### Lane comparison")
	fmt.Fprintln(output)
	if report.Hosted != nil {
		report.Hosted.WriteMarkdown(output)
		fmt.Fprintln(output)
	}
	report.Lanes.WriteMarkdown(output, summaryLimit)
	if report.Hosted != nil {
		report.Hosted.WriteUnavailableMarkdown(output, summaryUnavailable)
	}
}

// compareLanes reads the selected records and compares their lanes. A
// branch address also follows each unmatched failure to the run the product
// store names as its key's producer.
func compareLanes(ctx context.Context, workspace string, selected []string, since time.Duration, budget int, produced actionstrace.Producer) (laneReport, error) {
	if len(selected) == 0 {
		history, err := execution.History(workspace)
		if err != nil {
			return laneReport{}, err
		}
		if len(history) == 0 {
			return laneReport{}, errors.New("this checkout has no recorded run")
		}
		for _, run := range history {
			selected = append(selected, run.ID)
		}
	}
	var local []trace.Observed
	var reader *actionstrace.Reader
	branch := false
	for _, name := range selected {
		if !strings.HasPrefix(name, "https://") {
			records, err := execution.Records(recorded(workspace, name), localDomain)
			if err != nil {
				return laneReport{}, err
			}
			for _, record := range records {
				local = append(local, trace.Observe(record))
			}
			continue
		}
		if reader == nil {
			reader = actionstrace.NewReader(ctx, secrets.github)
			reader.Budget = budget
		}
		var err error
		if strings.Contains(name, "/tree/") {
			if branch {
				return laneReport{}, errors.New("a comparison reads one branch")
			}
			branch = true
			err = reader.ReadBranch(ctx, name, time.Now().Add(-since))
		} else {
			err = reader.ReadRun(ctx, name)
		}
		if err != nil {
			return laneReport{}, err
		}
	}
	if reader == nil {
		return laneReport{Lanes: trace.CompareLanes(local)}, nil
	}
	compare := func() trace.Lanes {
		return trace.CompareLanes(append(local[:len(local):len(local)], reader.History.Observed...))
	}
	lanes := compare()
	if branch {
		notes := reader.Follow(ctx, lanes.Unmatched, produced)
		lanes = compare()
		for _, comparisons := range [][]trace.LaneComparison{lanes.Matches, lanes.Unmatched} {
			for i := range comparisons {
				if note := notes[comparisons[i].Key]; note != "" {
					comparisons[i].Notes = append(comparisons[i].Notes, note)
				}
			}
		}
	}
	return laneReport{Lanes: lanes, Hosted: &reader.History}, nil
}

// reportLanes prints a lane comparison, and in a hosted job adds it to the
// job's summary. It reports what the records hold and succeeds whatever
// they hold.
func reportLanes(cmd *cobra.Command, selected []string, since time.Duration, budget int, asJSON bool) error {
	report, err := compareLanes(cmd.Context(), os.Getenv("BITMEADOW_WORKSPACE_ROOT"), selected, since, budget, storeProducers())
	if err != nil {
		return err
	}
	// The comparison is written before its summary: a summary that cannot
	// be written costs the job's page and never the record.
	if asJSON {
		encoder := json.NewEncoder(cmd.OutOrStdout())
		encoder.SetIndent("", "  ")
		err = encoder.Encode(report)
	} else {
		err = report.write(reportText{cmd.OutOrStdout()})
	}
	if err != nil {
		return err
	}
	if summary := os.Getenv("GITHUB_STEP_SUMMARY"); summary != "" {
		file, err := os.OpenFile(summary, os.O_APPEND|os.O_WRONLY, 0)
		if err != nil {
			return fmt.Errorf("open GITHUB_STEP_SUMMARY: %w", err)
		}
		report.writeMarkdown(reportText{file})
		return file.Close()
	}
	return nil
}
