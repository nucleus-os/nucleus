package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"slices"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

// qualified is what collider ci qualify decides for one attempt: each
// release's verdict, and the attempt's closed inventory once it is recorded.
type qualified struct {
	Revision  string           `json:"revision"`
	Run       int64            `json:"run"`
	Attempt   int              `json:"attempt"`
	Verdicts  []cijobs.Verdict `json:"verdicts"`
	Inventory string           `json:"inventory,omitempty"`
	Measure   cijobs.Measure   `json:"measure"`
}

// qualifyCommand judges releases against the store and the attempt's jobs.
func qualifyCommand() *cobra.Command {
	var trustedRoot string
	var record, githubOutput bool
	command := &cobra.Command{
		Use:   "qualify",
		Short: "Judge each release against the store and the attempt's jobs",
		Long: "Plan every hosted task again and judge each release against the closed " +
			"list of what it requires: the gates that check the revision must have " +
			"succeeded in this attempt, every required task must have a product in the " +
			"protected store under the key this revision derives, and every input must " +
			"have its reproduction record. Each release is judged alone, so a platform's " +
			"package qualifies while another platform's check is failed, cancelled or " +
			"suspended. Print each verdict, with the evidence of a release that " +
			"qualifies and otherwise each requirement that lacks evidence. With " +
			"--record, protected main records each qualification in the product store " +
			"by release and revision, where the first record of a release at a " +
			"revision stands, and the attempt's closed inventory. The command records " +
			"and does not judge the run: a failed job fails its run on its own.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			attempt, err := attemptOfJob("a qualification")
			if err != nil {
				return err
			}
			judged, err := judge(cmd.Context(), cmd.ErrOrStderr(), trustedRoot, attempt)
			if err != nil {
				return err
			}
			hosted := judged.hosted
			defer hosted.session.Close()
			decided := qualified{Revision: attempt.revision, Run: attempt.run, Attempt: attempt.attempt, Verdicts: judged.verdicts}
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
			for _, job := range judged.jobs {
				if job.Name != os.Getenv("GITHUB_JOB") && ended(job.Result) && job.Result != "success" && job.Result != "skipped" {
					inventory.Unsuccessful = append(inventory.Unsuccessful, job.Name)
				}
			}
			decided.Measure = inventory.Measure
			if recorder != nil {
				descriptor, err := recorder.inventory(cmd.Context(), inventory)
				if err != nil {
					return err
				}
				decided.Inventory = descriptor.Digest.String()
			}
			if err := summarize(cmd.ErrOrStderr(), func(w io.Writer) {
				cijobs.ReportVerdicts(w, attempt.revision, decided.Verdicts)
				inventory.Report(w)
			}); err != nil {
				return err
			}
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			if err := encoder.Encode(decided); err != nil || !githubOutput {
				return err
			}
			return stepOutputs(map[string]string{"qualified": strings.Join(qualifiedReleases(decided.Verdicts), " ")})
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&record, "record", false, "Record each qualification and the attempt's closed inventory in the product store, signed with the job's identity and written with the registry credentials in COLLIDER_REGISTRY_USER and COLLIDER_REGISTRY_TOKEN")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write the qualified releases, separated by spaces, as this step's qualified output")
	return command
}

// A judgement is one reading of an attempt: the plan against the store, how
// the attempt's jobs stood before it, and each release's verdict.
type judgement struct {
	hosted *hostedRun
	jobs   []cirun.Conclusion
	// records are the reproduction records of the stored inputs, by task.
	records  map[string]string
	verdicts []cijobs.Verdict
}

// judge reads the attempt's jobs and then plans against the store, so every
// job read as ended had published its products before the plan looked.
func judge(ctx context.Context, log io.Writer, trustedRoot string, attempt hostedAttempt) (*judgement, error) {
	jobs, err := cirun.Conclusions(ctx, cirun.ReadClient(secrets.coverage), attempt.run, attempt.attempt)
	if err != nil {
		return nil, err
	}
	hosted, err := planHosted(ctx, log, trustedRoot)
	if err != nil {
		return nil, err
	}
	judged := &judgement{hosted: hosted, jobs: jobs}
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
	// Each stored input of a release the run does not hold is asked about
	// once, however many releases read it.
	var inputs []string
	for _, release := range releases {
		if release.Held != "" {
			continue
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
			return cijobs.Evidence{}, false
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
	for _, release := range releases {
		verdict := cijobs.Qualify(release, evidence, judged.jobs)
		if verdict.Qualification != nil {
			verdict.Qualification.Revision = attempt.revision
			verdict.Qualification.Attempt.Run, verdict.Qualification.Attempt.Attempt = attempt.run, attempt.attempt
		}
		judged.verdicts = append(judged.verdicts, verdict)
	}
	return nil
}

// qualifiedReleases names the releases a judgement qualified.
func qualifiedReleases(verdicts []cijobs.Verdict) []string {
	var names []string
	for _, verdict := range verdicts {
		if verdict.Qualification != nil {
			names = append(names, verdict.Release)
		}
	}
	return names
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

// ended reports whether a job's result is a conclusion: a job still queued
// or running when the attempt is judged has not failed.
func ended(result string) bool {
	switch result {
	case "queued", "in_progress", "waiting", "pending", "requested":
		return false
	}
	return true
}
