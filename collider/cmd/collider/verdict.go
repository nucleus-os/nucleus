package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cijobs"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
)

// judged is what collider ci verdict decides for one attempt: how its jobs
// ended, each release's verdict, and on protected main the attempt's closed
// inventory once it is recorded.
type judged struct {
	cijobs.Outcome
	Verdicts  []cijobs.Verdict `json:"verdicts"`
	Candidate string           `json:"candidate,omitempty"`
	Inventory string           `json:"inventory,omitempty"`
	Measure   *cijobs.Measure  `json:"measure,omitempty"`
}

// failure says what the attempt shows against its revision. A job no
// machine took, and a release it leaves untested, show nothing.
func (decided judged) failure() error {
	found := slices.Clone(decided.Unsuccessful)
	for _, verdict := range decided.Verdicts {
		if verdict.Standing == cijobs.StandingFailed {
			found = append(found, verdict.Release)
		}
	}
	if len(found) == 0 {
		return nil
	}
	return fmt.Errorf("the attempt failed: %s", strings.Join(found, ", "))
}

// verdictCommand judges an attempt: its jobs, and each release against what
// they showed.
func verdictCommand() *cobra.Command {
	var trustedRoot, results, candidate, tests string
	var record bool
	command := &cobra.Command{
		Use:   "verdict",
		Short: "Judge a hosted run attempt and each release it tested",
		Long: "Read how the attempt's jobs ended, plan every hosted task again, and " +
			"judge each release against the closed list of what it requires: the gates " +
			"that check the revision must have succeeded in this attempt, every " +
			"required task must have a product in the protected store under the key " +
			"this revision derives. With --record, a protected push signs the tested " +
			"candidate and its closed inventory. With --qualify, the qualification workflow " +
			"requires the original gates, exact products and every independent reproduction " +
			"before recording qualification. A missing machine leaves its work untested.\n\n" +
			"With --tests, the attempt's plan says which of Collider's own tests each " +
			"system had to run. A system with none to run stands on the record that they " +
			"passed there under this revision's keys, and with --record what a system " +
			"did run is recorded in turn.\n\n" +
			"With --results, the attempt publishes nothing, as a pull request's: the " +
			"results its jobs kept stand for products the store lacks, nothing is " +
			"repeated, and a release that meets the rest has passed, which qualifies " +
			"nothing.\n\n" +
			"Once it has printed the verdicts, the command fails when a job or a " +
			"release failed. A missing machine fails nothing.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			attempt, err := attemptOfJob("a verdict")
			if err != nil {
				return err
			}
			if record {
				if err := testingPush.require(); err != nil {
					return err
				}
			}
			var built map[string]cijobs.Evidence
			if results != "" {
				if built, err = readResults(results); err != nil {
					return err
				}
			}
			var planned map[string]cijobs.Tests
			if tests != "" {
				if err := json.Unmarshal([]byte(tests), &planned); err != nil {
					return fmt.Errorf("read the planned tests of Collider: %w", err)
				}
			}
			judged, err := judge(cmd.Context(), cmd.ErrOrStderr(), trustedRoot, attempt, built, planned, candidate)
			if err != nil {
				return err
			}
			hosted := judged.hosted
			defer hosted.session.Close()
			decided := judged.decided
			if built != nil {
				if err := summarize(cmd.ErrOrStderr(), func(w io.Writer) {
					cijobs.ReportVerdicts(w, attempt.revision, decided.Verdicts)
					decided.Report(w)
				}); err != nil {
					return err
				}
				return errors.Join(printJSON(cmd, decided), decided.failure())
			}
			var recorder *recorder
			if record || candidate != "" {
				signing := product.NewSigner
				if candidate != "" {
					signing = product.NewQualificationSigner
				}
				if recorder, err = newRecorder(hosted.options.Verifier, signing); err != nil {
					return err
				}
			}
			if record {
				for _, tests := range judged.passed {
					if err := recorder.tested(cmd.Context(), attempt.revision, tests); err != nil {
						return err
					}
				}
			}
			recorded := map[string]string{}
			for index := range decided.Verdicts {
				verdict := &decided.Verdicts[index]
				if verdict.Standing != cijobs.StandingQualified || candidate == "" || recorder == nil {
					continue
				}
				// A rerun judges every release again, and what a publication
				// names must not move under it.
				_, earlier, found, err := hosted.options.Verifier.Qualified(cmd.Context(), hosted.options.Repository, verdict.Release, attempt.revision)
				if err != nil {
					return fmt.Errorf("read the qualification of %s: %w", verdict.Release, err)
				}
				if !found {
					data, err := json.Marshal(verdict.Qualification)
					if err != nil {
						return err
					}
					if earlier, err = product.MarkQualified(cmd.Context(), recorder.repository, verdict.Release, attempt.revision, data, recorder.sign(cmd.Context())); err != nil {
						return fmt.Errorf("record the qualification of %s: %w", verdict.Release, err)
					}
				}
				verdict.Record = earlier.Digest.String()
				recorded[verdict.Release] = verdict.Record
			}
			inventory := hosted.inventory(attempt, product.Closed, judged.records)
			inventory.Qualifications = recorded
			inventory.Releases = map[string]string{}
			for _, verdict := range decided.Verdicts {
				inventory.Releases[verdict.Release] = verdict.Standing
			}
			inventory.Unstarted, inventory.Unsuccessful = decided.Unstarted, decided.Unsuccessful
			decided.Measure = &inventory.Measure
			if recorder != nil {
				descriptor, err := recorder.inventory(cmd.Context(), inventory)
				if err != nil {
					return err
				}
				decided.Inventory = descriptor.Digest.String()
				if record {
					decided.Candidate, err = recorder.candidate(cmd.Context(), decided)
					if err != nil {
						return err
					}
				}
			}
			if err := summarize(cmd.ErrOrStderr(), func(w io.Writer) {
				cijobs.ReportVerdicts(w, attempt.revision, decided.Verdicts)
				decided.Report(w)
				inventory.Report(w)
				if decided.Candidate != "" {
					fmt.Fprintf(w, "\nTested candidate `%s` at `%s`.\n", decided.Candidate, attempt.revision)
				}
			}); err != nil {
				return err
			}
			return errors.Join(printJSON(cmd, decided), decided.failure())
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&record, "record", false, "Record the protected push's tested candidate and closed inventory")
	flags.StringVar(&candidate, "qualify", "", "Close qualification for this signed candidate digest on protected main")
	flags.StringVar(&results, "results", "", "Judge an attempt that publishes nothing by the results its jobs kept in this directory")
	flags.StringVar(&tests, "tests", "", "The tests output of the attempt's plan: which of Collider's own tests each system had to run")
	command.MarkFlagsMutuallyExclusive("record", "results", "qualify")
	return command
}

// readResults reads the results files under directory, which an attempt's
// jobs wrote with collider build --results.
func readResults(directory string) (map[string]cijobs.Evidence, error) {
	var results []plan.Result
	err := filepath.WalkDir(directory, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		var kept []plan.Result
		if err := json.Unmarshal(data, &kept); err != nil {
			return fmt.Errorf("read the results in %s: %w", path, err)
		}
		results = append(results, kept...)
		return nil
	})
	return cijobs.Built(results), err
}

// A judgement is one reading of an attempt: the plan against the store, how
// the attempt's jobs stood before it, and each release's verdict.
type judgement struct {
	hosted *hostedRun
	// jobs are all the attempt's, with each check that stands on a record of
	// Collider's tests as passed, and decided holds those that had ended.
	jobs []cirun.Conclusion
	// passed are the systems that ran every test of Collider this revision
	// still had to show there, and reused the records that stood for a
	// check, by its name.
	passed []ownTests
	reused map[string]string
	// built is what the jobs of an attempt that publishes nothing built, by
	// task, and nil for one that publishes.
	built map[string]cijobs.Evidence
	// records are the reproduction records of the stored inputs, by task.
	records map[string]string
	decided judged
}

// judge reads the attempt's jobs and then plans against the store, so every
// job read as ended had published its products before the plan looked.
func judge(ctx context.Context, log io.Writer, trustedRoot string, attempt hostedAttempt, built map[string]cijobs.Evidence,
	planned map[string]cijobs.Tests, candidate string) (*judgement, error) {
	jobs, err := cirun.Conclusions(ctx, cirun.ReadClient(secrets.coverage), attempt.run, attempt.attempt)
	if err != nil {
		return nil, err
	}
	hosted, err := planHosted(ctx, log, trustedRoot)
	if err != nil {
		return nil, err
	}
	judged := &judgement{hosted: hosted, jobs: jobs, built: built}
	judged.decided.Outcome = cijobs.Conclude(jobs)
	judged.decided.Revision, judged.decided.Run, judged.decided.Attempt = attempt.revision, attempt.run, attempt.attempt
	// A qualification carries the gates of the push it completes.
	if candidate == "" {
		err = judged.ownTests(ctx, planned)
	}
	if err == nil {
		err = judged.decide(ctx, attempt, candidate)
	}
	if err != nil {
		return nil, errors.Join(err, hosted.session.Close())
	}
	return judged, nil
}

// ownTests reads what the attempt shows of Collider's tests on each system
// that runs only those a change reaches.
func (judged *judgement) ownTests(ctx context.Context, planned map[string]cijobs.Tests) error {
	standing, err := judged.hosted.ownTests(ctx)
	if err != nil {
		return err
	}
	judged.reused = map[string]string{}
	for _, tests := range standing {
		var ran bool
		judged.jobs, ran = cijobs.Tested(judged.jobs, tests.gate, tests.outstanding, planned[tests.system])
		switch {
		case ran:
			judged.passed = append(judged.passed, tests)
		case len(tests.outstanding) == 0:
			judged.reused[tests.gate] = tests.record
		}
	}
	return nil
}

func (judged *judgement) decide(ctx context.Context, attempt hostedAttempt, candidate string) error {
	hosted := judged.hosted
	releases, err := hosted.selection.Releases(catalog.Releases)
	if err != nil {
		return err
	}
	// Each stored input of a release is asked about once, however many
	// releases read it.
	var inputs []string
	for _, release := range releases {
		if judged.built != nil {
			break
		}
		for _, name := range release.Inputs {
			if _, stored := hosted.stored(name); stored && !slices.Contains(inputs, name) {
				inputs = append(inputs, name)
			}
		}
	}
	if judged.records, err = hosted.reproductions(ctx, inputs); err != nil {
		return err
	}
	stored := hosted.evidence(judged.records)
	evidence := func(name string) (cijobs.Evidence, bool) {
		if item, ok := stored(name); ok {
			return item, true
		}
		item, ok := judged.built[name]
		return item, ok
	}
	var tested map[string]cijobs.Qualification
	if candidate != "" {
		tested, err = hosted.candidate(ctx, candidate, releases, judged.records)
		if err != nil {
			return err
		}
	}
	proven := make(map[string]bool, len(judged.records))
	for name, record := range judged.records {
		proven[name] = record != ""
	}
	work, err := hosted.selection.Work(catalog.Releases, proven)
	if err != nil {
		return err
	}
	work.Unpublished = judged.built != nil
	work.Testing = !work.Unpublished && candidate == ""
	for _, release := range releases {
		jobs := judged.jobs
		if tested != nil {
			original, selected := tested[release.Name]
			if !selected {
				continue
			}
			jobs = slices.Concat(original.Attempt.Jobs, jobs)
		}
		verdict := cijobs.Qualify(release, evidence, jobs, work)
		if verdict.Qualification != nil {
			verdict.Qualification.Revision = attempt.revision
			verdict.Qualification.Attempt.Run, verdict.Qualification.Attempt.Attempt = attempt.run, attempt.attempt
			for _, gate := range release.Gates {
				if record, ok := judged.reused[gate]; ok {
					verdict.Qualification.Attempt.Reuse(gate, record)
				}
			}
			if tested != nil {
				verdict.Qualification.Attempt = tested[release.Name].Attempt
				verdict.Qualification.Candidate = candidate
			}
		}
		judged.decided.Verdicts = append(judged.decided.Verdicts, verdict)
	}
	return nil
}

// qualifiedCommand reads a release's qualification at a revision.
func qualifiedCommand() *cobra.Command {
	var trustedRoot string
	command := &cobra.Command{
		Use:   "qualified RELEASE REVISION",
		Short: "Print a release's verified qualification at a revision",
		Long: "Read from the product store the record that protected main qualified a " +
			"release at a revision, verify its proof, and print the record's digest " +
			"with its evidence: the gates of the attempt that qualified it, and the " +
			"key, product, outputs and reproduction of what it requires. Fail when " +
			"the store holds no such record. An unsigned record, one whose proof is " +
			"not protected main's, and one that names another release or revision " +
			"are none.",
		Args: cobra.ExactArgs(2),
		RunE: func(cmd *cobra.Command, args []string) error {
			repository, err := productRepository(productStore)
			if err != nil {
				return err
			}
			verifier, err := product.NewVerifier(trustedRoot)
			if err != nil {
				return err
			}
			evidence, descriptor, found, err := verifier.Qualified(cmd.Context(), repository, args[0], args[1])
			if err != nil {
				return err
			}
			if !found {
				return fmt.Errorf("%s is not qualified at %s: the protected store holds no qualification of it", args[0], args[1])
			}
			var qualification cijobs.Qualification
			if err := json.Unmarshal(evidence, &qualification); err != nil {
				return fmt.Errorf("read the qualification of %s: %w", args[0], err)
			}
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			return encoder.Encode(struct {
				Record        string               `json:"record"`
				Qualification cijobs.Qualification `json:"qualification"`
			}{descriptor.Digest.String(), qualification})
		},
	}
	command.Flags().StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	return command
}
