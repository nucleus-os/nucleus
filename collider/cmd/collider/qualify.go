package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"slices"
	"strings"
	"time"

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
	var only []string
	var await time.Duration
	command := &cobra.Command{
		Use:   "qualify",
		Short: "Judge each release against the store and the attempt's jobs",
		Long: "Plan every hosted task again and judge each release against the closed " +
			"list of what it requires: the gates that check the revision must have " +
			"succeeded in this attempt, every required task must have a product in the " +
			"protected store under the key this revision derives, and every input must " +
			"have its reproduction record. Each release is judged alone, so a platform's " +
			"package qualifies while another platform's check is running, failed, " +
			"cancelled or suspended. Print each verdict, with the evidence of a release " +
			"that qualifies and otherwise each requirement that lacks evidence. With " +
			"--release, judge only the named releases, as a platform's own jobs do once " +
			"they have ended; with --await-jobs, first wait while a job of the attempt " +
			"that may still supply what such a release lacks has not ended, and for no " +
			"other job. With --record, protected main records each qualification in the " +
			"product store by release and revision, where the first record of a release " +
			"at a revision stands, and, when it judges every release, the attempt's " +
			"closed inventory. The command records and does not judge the run: a failed " +
			"job fails its run on its own.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			for _, name := range only {
				if !slices.Contains(catalog.Releases, name) {
					return fmt.Errorf("the catalog releases no %s", name)
				}
			}
			attempt, err := attemptOfJob("a qualification")
			if err != nil {
				return err
			}
			client := cirun.ReadClient(os.Getenv("COLLIDER_COVERAGE_TOKEN"))
			deadline := time.Now().Add(await)
			var judged *judgement
			for {
				if judged, err = judge(cmd.Context(), cmd.ErrOrStderr(), trustedRoot, client, attempt, only); err != nil {
					return err
				}
				pending := pendingJobs(judged.jobs, judged.awaited)
				if len(pending) == 0 || !time.Now().Before(deadline) {
					break
				}
				// The plan is taken again once they have ended: what they
				// published is in the store by then.
				if err := judged.hosted.session.Close(); err != nil {
					return err
				}
				fmt.Fprintf(cmd.ErrOrStderr(), "awaiting %s, which may still supply what a release lacks\n", strings.Join(pending, ", "))
				if err := awaitJobs(cmd.Context(), client, attempt, judged.awaited, deadline); err != nil {
					return err
				}
			}
			hosted := judged.hosted
			defer hosted.session.Close()
			decided := qualified{Revision: attempt.revision, Run: attempt.run, Attempt: attempt.attempt, Verdicts: judged.verdicts}
			var recorder *recorder
			if record {
				if recorder, err = newRecorder(hosted.options.Verifier, false); err != nil {
					return err
				}
			}
			recorded := map[string]string{}
			for index := range decided.Verdicts {
				verdict := &decided.Verdicts[index]
				if verdict.Qualification == nil || recorder == nil {
					continue
				}
				// A platform's own jobs qualify its package before the
				// attempt's last job judges every release again, and what a
				// publication names must not move under it.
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
			report := func(w io.Writer) { cijobs.ReportVerdicts(w, attempt.revision, decided.Verdicts) }
			if len(only) == 0 {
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
				report = func(w io.Writer) {
					cijobs.ReportVerdicts(w, attempt.revision, decided.Verdicts)
					inventory.Report(w)
				}
			}
			if err := summarize(cmd.ErrOrStderr(), report); err != nil {
				return err
			}
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			if err := encoder.Encode(decided); err != nil || !githubOutput {
				return err
			}
			return stepOutputs(qualifiedOutputs(decided.Verdicts, len(only) == 1))
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&record, "record", false, "Record each qualification, and when judging every release the attempt's closed inventory, in the product store, signed with the job's identity and written with the registry credentials in COLLIDER_REGISTRY_USER and COLLIDER_REGISTRY_TOKEN")
	flags.StringArrayVar(&only, "release", nil, "Judge only this release; repeat for several (default: every release, with the attempt's closed inventory)")
	flags.DurationVar(&await, "await-jobs", 0, "How long to wait for the attempt's jobs that may still supply what a judged release lacks")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write the qualified releases, separated by spaces, as this step's qualified output, and for a single --release that qualified its record and the digest of its package")
	return command
}

// A judgement is one reading of an attempt: the plan against the store, how
// the attempt's jobs stood before it, each release's verdict, and the jobs
// that may still supply what an unqualified release lacks.
type judgement struct {
	hosted *hostedRun
	jobs   []cirun.Conclusion
	// records are the reproduction records of the stored inputs, by task.
	records  map[string]string
	verdicts []cijobs.Verdict
	awaited  []string
}

// judge reads the attempt's jobs and then plans against the store, so every
// job read as ended had published its products before the plan looked. only
// names the releases to judge; none means every release.
func judge(ctx context.Context, log io.Writer, trustedRoot string, client *http.Client, attempt hostedAttempt, only []string) (*judgement, error) {
	jobs, err := cirun.Conclusions(ctx, client, attempt.run, attempt.attempt)
	if err != nil {
		return nil, err
	}
	hosted, err := planHosted(ctx, log, trustedRoot)
	if err != nil {
		return nil, err
	}
	judged := &judgement{hosted: hosted, jobs: jobs}
	if err := judged.decide(ctx, attempt, only); err != nil {
		return nil, errors.Join(err, hosted.session.Close())
	}
	return judged, nil
}

func (judged *judgement) decide(ctx context.Context, attempt hostedAttempt, only []string) error {
	hosted := judged.hosted
	releases, err := hosted.selection.Releases(catalog.Releases)
	if err != nil {
		return err
	}
	if len(only) > 0 {
		releases = slices.DeleteFunc(releases, func(release cijobs.Release) bool { return !slices.Contains(only, release.Name) })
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
		} else {
			for _, name := range hosted.selection.Awaited(release, evidence) {
				if !slices.Contains(judged.awaited, name) {
					judged.awaited = append(judged.awaited, name)
				}
			}
		}
		judged.verdicts = append(judged.verdicts, verdict)
	}
	return nil
}

// pendingJobs are the named jobs an attempt has not seen end: one still
// queued or running, and one the attempt has yet to create, as a job is
// while what it needs runs.
func pendingJobs(jobs []cirun.Conclusion, names []string) []string {
	var pending []string
	for _, name := range names {
		at := slices.IndexFunc(jobs, func(job cirun.Conclusion) bool { return job.Name == name })
		if at < 0 || !ended(jobs[at].Result) {
			pending = append(pending, name)
		}
	}
	return pending
}

// awaitJobs returns once the named jobs of the attempt have ended, or at the
// deadline. A read that fails is taken again: the wait is for the jobs, and
// the judgement that follows reads them anew.
func awaitJobs(ctx context.Context, client *http.Client, attempt hostedAttempt, names []string, deadline time.Time) error {
	for time.Now().Before(deadline) {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(30 * time.Second):
		}
		jobs, err := cirun.Conclusions(ctx, client, attempt.run, attempt.attempt)
		if err == nil && len(pendingJobs(jobs, names)) == 0 {
			return nil
		}
	}
	return nil
}

// qualifiedOutputs are the step outputs of a judgement: the releases that
// qualified, and for a single release that did, the record and the digest
// of the package it publishes.
func qualifiedOutputs(verdicts []cijobs.Verdict, single bool) map[string]string {
	var names []string
	for _, verdict := range verdicts {
		if verdict.Qualification != nil {
			names = append(names, verdict.Release)
		}
	}
	values := map[string]string{"qualified": strings.Join(names, " ")}
	if single && len(names) == 1 {
		values["record"], values["package"] = verdicts[0].Record, packageDigest(*verdicts[0].Qualification)
	}
	return values
}

// packageDigest is the digest of what a qualified release publishes: its
// own task's one output.
func packageDigest(qualification cijobs.Qualification) string {
	for _, input := range qualification.Inputs {
		if input.Task == qualification.Release && len(input.Outputs) == 1 {
			for _, output := range input.Outputs {
				return output
			}
		}
	}
	return ""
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
