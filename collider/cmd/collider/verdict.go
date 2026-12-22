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

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

// judged is what collider ci verdict decides for one attempt: how its jobs
// ended, each release's verdict, and on protected main the attempt's closed
// inventory once it is recorded.
type judged struct {
	cijobs.Outcome
	Verdicts  []cijobs.Verdict `json:"verdicts"`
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
	var trustedRoot, results string
	var record bool
	command := &cobra.Command{
		Use:   "verdict",
		Short: "Judge a hosted run attempt and each release it tested",
		Long: "Read how the attempt's jobs ended, plan every hosted task again, and " +
			"judge each release against the closed list of what it requires: the gates " +
			"that check the revision must have succeeded in this attempt, every " +
			"required task must have a product in the protected store under the key " +
			"this revision derives, and every input must have its reproduction record. " +
			"Print each verdict with its evidence or each requirement that lacks it. A " +
			"release that lacks only what jobs without a machine would have shown is " +
			"untested, and any other that does not qualify has failed.\n\n" +
			"With --record, protected main records each qualification in the product " +
			"store by release and revision, where the first record of a release at a " +
			"revision stands, and the attempt's closed inventory.\n\n" +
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
			var built map[string]cijobs.Evidence
			if results != "" {
				if built, err = readResults(results); err != nil {
					return err
				}
			}
			judged, err := judge(cmd.Context(), cmd.ErrOrStderr(), trustedRoot, attempt, built)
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
			if record {
				if recorder, err = newRecorder(hosted.options.Verifier, product.NewSigner); err != nil {
					return err
				}
			}
			recorded := map[string]string{}
			for index := range decided.Verdicts {
				verdict := &decided.Verdicts[index]
				if verdict.Qualification == nil || recorder == nil {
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
			}
			if err := summarize(cmd.ErrOrStderr(), func(w io.Writer) {
				cijobs.ReportVerdicts(w, attempt.revision, decided.Verdicts)
				decided.Report(w)
				inventory.Report(w)
			}); err != nil {
				return err
			}
			return errors.Join(printJSON(cmd, decided), decided.failure())
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&record, "record", false, "Record each qualification and the attempt's closed inventory in the product store, signed with the job's identity and written with the registry credentials in COLLIDER_REGISTRY_USER and COLLIDER_REGISTRY_TOKEN")
	flags.StringVar(&results, "results", "", "Judge an attempt that publishes nothing by the results its jobs kept in this directory")
	command.MarkFlagsMutuallyExclusive("record", "results")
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
	// jobs are all the attempt's, and decided holds those that had ended.
	jobs []cirun.Conclusion
	// built is what the jobs of an attempt that publishes nothing built, by
	// task, and nil for one that publishes.
	built map[string]cijobs.Evidence
	// records are the reproduction records of the stored inputs, by task.
	records map[string]string
	decided judged
}

// judge reads the attempt's jobs and then plans against the store, so every
// job read as ended had published its products before the plan looked.
func judge(ctx context.Context, log io.Writer, trustedRoot string, attempt hostedAttempt, built map[string]cijobs.Evidence) (*judgement, error) {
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
	if err := judged.decide(ctx, attempt); err != nil {
		return nil, errors.Join(err, hosted.session.Close())
	}
	return judged, nil
}

func (judged *judgement) decide(ctx context.Context, attempt hostedAttempt) error {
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
	keys := map[string]string{}
	for _, result := range hosted.results {
		if !result.Local {
			keys[result.Task] = result.Key
		}
	}
	evidence := func(name string) (cijobs.Evidence, bool) {
		verified, found := hosted.session.Stored(name)
		if !found || keys[name] == "" {
			built, found := judged.built[name]
			return built, found
		}
		found = verified.TaskKey == keys[name]
		outputs := make(map[string]string, len(verified.Outputs))
		for slot, output := range verified.Outputs {
			outputs[slot] = output.Digest.String()
		}
		return cijobs.Evidence{
			Task: name, Key: keys[name], Product: verified.Manifest.Digest.String(),
			Outputs: outputs, Reproduction: judged.records[name],
		}, found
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
	for _, release := range releases {
		verdict := cijobs.Qualify(release, evidence, judged.jobs, work)
		if verdict.Qualification != nil {
			verdict.Qualification.Revision = attempt.revision
			verdict.Qualification.Attempt.Run, verdict.Qualification.Attempt.Attempt = attempt.run, attempt.attempt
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
