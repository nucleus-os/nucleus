package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"slices"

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

// qualifyCommand judges each release once the attempt's checks have ended.
func qualifyCommand() *cobra.Command {
	var trustedRoot string
	var record bool
	command := &cobra.Command{
		Use:   "qualify",
		Short: "Judge each release against the store and the attempt's jobs",
		Long: "Plan every hosted task again, once the attempt's checks have ended, and " +
			"judge each release against the closed list of what it requires: the gates " +
			"that check the revision must have succeeded in this attempt, every required " +
			"task must have a product in the protected store under the key this revision " +
			"derives, and every input must have its reproduction record. Each release is " +
			"judged alone, so a platform's package qualifies while another platform's " +
			"check is failed, cancelled or suspended. Print each verdict, with the " +
			"evidence of a release that qualifies and otherwise each requirement that " +
			"lacks evidence. With --record, protected main records each qualification in " +
			"the product store by release and revision, and the attempt's closed " +
			"inventory. The command records and does not judge the run: a failed job " +
			"fails its run on its own.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			attempt, err := attemptOfJob("a qualification")
			if err != nil {
				return err
			}
			jobs, err := cirun.Conclusions(cmd.Context(), cirun.ReadClient(os.Getenv("COLLIDER_COVERAGE_TOKEN")), attempt.run, attempt.attempt)
			if err != nil {
				return err
			}
			hosted, err := planHosted(cmd.Context(), cmd.ErrOrStderr(), trustedRoot)
			if err != nil {
				return err
			}
			defer hosted.session.Close()
			releases, err := hosted.selection.Releases(catalog.Releases)
			if err != nil {
				return err
			}
			// Each stored input of a release the run does not hold is asked
			// about once, however many releases read it.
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
			records, err := hosted.reproductions(cmd.Context(), inputs)
			if err != nil {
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
					Outputs: outputs, Reproduction: records[name],
				}, found
			}
			decided := qualified{Revision: attempt.revision, Run: attempt.run, Attempt: attempt.attempt}
			var recorder *recorder
			if record {
				if recorder, err = newRecorder(hosted.options.Verifier, false); err != nil {
					return err
				}
			}
			recorded := map[string]string{}
			for _, release := range releases {
				verdict := cijobs.Qualify(release, evidence, jobs)
				if verdict.Qualification != nil {
					verdict.Qualification.Revision = attempt.revision
					verdict.Qualification.Attempt.Run, verdict.Qualification.Attempt.Attempt = attempt.run, attempt.attempt
					if recorder != nil {
						data, err := json.Marshal(verdict.Qualification)
						if err != nil {
							return err
						}
						descriptor, err := product.MarkQualified(cmd.Context(), recorder.repository, release.Name, attempt.revision, data, recorder.sign(cmd.Context()))
						if err != nil {
							return fmt.Errorf("record the qualification of %s: %w", release.Name, err)
						}
						verdict.Record = descriptor.Digest.String()
						recorded[release.Name] = verdict.Record
					}
				}
				decided.Verdicts = append(decided.Verdicts, verdict)
			}
			inventory := hosted.inventory(attempt, product.Closed, records)
			inventory.Qualifications = recorded
			for _, job := range jobs {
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
			return encoder.Encode(decided)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&record, "record", false, "Record each qualification and the attempt's closed inventory in the product store, signed with the job's identity and written with the registry credentials in COLLIDER_REGISTRY_USER and COLLIDER_REGISTRY_TOKEN")
	return command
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
