package main

import (
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"os"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/role"
)

// jobsCommand plans a hosted run: which jobs have work, and the key of every
// task, which each job must derive alike.
func jobsCommand() *cobra.Command {
	var trustedRoot, stage string
	var githubOutput bool
	command := &cobra.Command{
		Use:   "jobs",
		Short: "Divide the hosted tasks with work among a run's jobs",
		Long: "Plan every task hosted CI runs without executing, and print the jobs that " +
			"have work, each with its runner and its tasks, with the key of every task " +
			"this host derived, the jobs that repeat what the run builds of what it " +
			"releases, and the jobs of a sweep, which repeat every product the store " +
			"holds. A reproduction job also repeats a product a release reuses when " +
			"the store records no reproduction of it. The hosted availability policy, " +
			cijobs.PolicyPath + ", suspends targets and runner roles: coverage reports " +
			"each hosted task the run leaves outstanding, suspended by the policy or " +
			"blocked on a product no available role produces, checks the roles whose " +
			"own checks run, probes the suspended roles, releases each release with " +
			"the closed list of what it requires, the gates, checks and inputs that " +
			"follow from its targets, and why the run holds it, and fetches the " +
			"releases each available role retrieves in a sweep. With --github-output, " +
			"also write the step outputs shares, sweep, checks, probes, fetches and " +
			"keys, and for each role its jobs and the tasks its " +
			"reproduction job repeats. With --inventory, protected main records the " +
			"plan in the product store as an inventory of the attempt: opened, by a " +
			"push's plan before any job publishes, or swept, by a sweep whose jobs all " +
			"succeeded.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			var attempt hostedAttempt
			switch stage {
			case "":
			case product.Opened, product.Swept:
				// Fail before planning when the job cannot record.
				var err error
				if attempt, err = attemptOfJob("an inventory"); err != nil {
					return err
				}
			case product.Closed:
				return fmt.Errorf("collider ci qualify records the closed inventory, with the attempt's qualifications")
			default:
				return fmt.Errorf("--inventory takes %s or %s, not %q", product.Opened, product.Swept, stage)
			}
			if githubOutput && os.Getenv("GITHUB_STEP_SUMMARY") != "" {
				// Observe alongside planning. A slow baseline service can
				// never delay a build or turn an unknown scope into a skip.
				ctx, cancel := context.WithTimeout(cmd.Context(), 20*time.Second)
				defer cancel()
				type observation struct {
					coverage cirun.Coverage
					err      error
				}
				results := make(chan observation, 1)
				go func() {
					coverage, err := cirun.CheckCoverage(ctx, cirun.ReadClient(secrets.coverage), os.Getenv("NUCLEUS_WORKSPACE_ROOT"))
					results <- observation{coverage, err}
				}()
				defer func() {
					file, err := os.OpenFile(os.Getenv("GITHUB_STEP_SUMMARY"), os.O_APPEND|os.O_WRONLY, 0)
					if err != nil {
						return
					}
					defer file.Close()
					var coverage cirun.Coverage
					select {
					case result := <-results:
						if result.err != nil {
							fmt.Fprintf(cmd.ErrOrStderr(), "check selection requires full verification: %v\n", result.err)
						} else {
							coverage = result.coverage
						}
					default:
						fmt.Fprintln(cmd.ErrOrStderr(), "check selection requires full verification: coverage not ready when planning finished")
					}
					cijobs.ReportCheckScope(io.MultiWriter(file, cmd.ErrOrStderr()), coverage)
				}()
			}
			hosted, err := planHosted(cmd.Context(), cmd.ErrOrStderr(), trustedRoot)
			if err != nil {
				return err
			}
			defer hosted.session.Close()
			tasks, results, selection := hosted.tasks, hosted.results, hosted.selection
			decided := hostedPlan{Coverage: selection.Coverage(), Checks: selection.Available(), Probes: selection.Probes(), Keys: map[string]string{}}
			if decided.Releases, err = selection.Releases(catalog.Releases); err != nil {
				return err
			}
			reportCoverage(cmd.ErrOrStderr(), decided.Coverage, decided.Releases)
			if decided.Jobs, err = selection.Divide(); err != nil {
				return err
			}
			if err := cijobs.Budget(decided.Jobs, tasks); err != nil {
				return err
			}
			reused, err := selection.Reused(catalog.Releases)
			if err != nil {
				return err
			}
			records, err := hosted.reproductions(cmd.Context(), reused)
			if err != nil {
				return err
			}
			proven := make(map[string]bool, len(records))
			for name, record := range records {
				proven[name] = record != ""
			}
			if decided.Reproduce, err = selection.Reproduce(catalog.Releases, proven); err != nil {
				return err
			}
			if decided.Sweep, err = selection.Sweep(); err != nil {
				return err
			}
			for _, result := range results {
				if result.Key != "" && !result.Local {
					decided.Keys[result.Task] = result.Key
				}
			}
			decided.Jobs, decided.Reproduce, decided.Sweep = listed(decided.Jobs), listed(decided.Reproduce), listed(decided.Sweep)
			decided.Fetches = selection.Fetches(decided.Releases)
			if stage != "" {
				// The record of what a push may publish precedes its first
				// product: no job starts before this step ends, and a plan
				// that cannot record it fails.
				signing := product.NewSigner
				if stage == product.Swept {
					signing = product.NewSweepSigner
				}
				recorder, err := newRecorder(hosted.options.Verifier, signing)
				if err != nil {
					return err
				}
				inventory := hosted.inventory(attempt, stage, records)
				descriptor, err := recorder.inventory(cmd.Context(), inventory)
				if err != nil {
					return err
				}
				decided.Inventory = descriptor.Digest.String()
				if err := summarize(cmd.ErrOrStderr(), inventory.Report); err != nil {
					return err
				}
				fmt.Fprintf(cmd.ErrOrStderr(), "Recorded the attempt's %s inventory as %s.\n", stage, decided.Inventory)
			}
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			if err := encoder.Encode(decided); err != nil || !githubOutput {
				return err
			}
			if decided.partial() {
				// The run's page shows an annotation before any job's log.
				outstanding := len(decided.Coverage.Suspended) + len(decided.Coverage.Blocked)
				fmt.Fprintf(cmd.ErrOrStderr(), "::warning title=Partial hosted coverage::%d of %d hosted tasks are outstanding and %d of %d releases are held; the plan's summary names each.\n",
					outstanding, decided.Coverage.Selected+outstanding, len(decided.Releases)-len(decided.publishable()), len(decided.Releases))
			}
			if summary := os.Getenv("GITHUB_STEP_SUMMARY"); summary != "" && decided.partial() {
				file, err := os.OpenFile(summary, os.O_APPEND|os.O_WRONLY, 0)
				if err != nil {
					return fmt.Errorf("open GITHUB_STEP_SUMMARY: %w", err)
				}
				reportCoverage(file, decided.Coverage, decided.Releases)
				if err := file.Close(); err != nil {
					return err
				}
			}
			file, err := os.OpenFile(os.Getenv("GITHUB_OUTPUT"), os.O_WRONLY|os.O_APPEND, 0)
			if err != nil {
				return fmt.Errorf("open GITHUB_OUTPUT: %w", err)
			}
			defer file.Close()
			return writeOutputs(file, decided)
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write the plan as this step's outputs, and its partial coverage to the job summary")
	flags.StringVar(&stage, "inventory", "", "Record the plan in the product store as the attempt's inventory at this stage, opened or swept, signed with the job's identity and written with the registry credentials in COLLIDER_REGISTRY_USER and COLLIDER_REGISTRY_TOKEN")
	return command
}

// hostedPlan is what collider ci jobs decides for one run: the jobs with
// work, what is repeated before a release, the sweep, every key, and what
// the availability policy makes of the run. Checks are the roles whose own
// checks run, Probes the suspended roles a run only looks at, and Releases
// what it may publish.
type hostedPlan struct {
	Jobs      []cijobs.Job      `json:"jobs"`
	Reproduce []cijobs.Job      `json:"reproduce"`
	Sweep     []cijobs.Job      `json:"sweep"`
	Keys      map[string]string `json:"keys"`
	Coverage  cijobs.Coverage   `json:"coverage"`
	Checks    []cijobs.Host     `json:"checks"`
	Probes    []cijobs.Probe    `json:"probes"`
	Releases  []cijobs.Release  `json:"releases"`
	// Fetches are the releases each available role retrieves in a sweep.
	Fetches []cijobs.Fetch `json:"fetches"`
	// Inventory is the digest of the inventory the plan recorded, when it
	// recorded one.
	Inventory string `json:"inventory,omitempty"`
}

// partial reports whether the run leaves any hosted task or release out.
func (decided hostedPlan) partial() bool {
	return len(decided.Coverage.Suspended)+len(decided.Coverage.Blocked) > 0 ||
		slices.ContainsFunc(decided.Releases, func(release cijobs.Release) bool { return release.Held != "" })
}

// publishable names the releases the run may qualify for publication.
func (decided hostedPlan) publishable() []string {
	names := []string{}
	for _, release := range decided.Releases {
		if release.Held == "" {
			names = append(names, release.Name)
		}
	}
	return names
}

// reproductions asks the store, for each reused product a release reads,
// for the record of its reproduction, and answers with each record's digest,
// empty where the store holds none. stored gives the product the plan
// verified for a task.
func reproductions(ctx context.Context, reused []string, stored func(string) (product.Metadata, bool),
	recorded func(context.Context, product.Metadata) (string, error)) (map[string]string, error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	var (
		mu      sync.Mutex
		pending sync.WaitGroup
		failure error
	)
	proven := make(map[string]string, len(reused))
	slots := make(chan struct{}, 16)
	for _, name := range reused {
		metadata, found := stored(name)
		if !found {
			failure = fmt.Errorf("the plan reuses %s and holds no product for it", name)
			break
		}
		slots <- struct{}{}
		pending.Go(func() {
			defer func() { <-slots }()
			record, err := recorded(ctx, metadata)
			mu.Lock()
			defer mu.Unlock()
			if err != nil && failure == nil {
				failure = fmt.Errorf("look up the reproduction of %s: %w", name, err)
				cancel()
			}
			proven[name] = record
		})
	}
	pending.Wait()
	return proven, failure
}

// reportCoverage writes what the run verifies of the hosted catalog and what
// it leaves outstanding: each suspension with what it takes out, each
// blocked task with the path to the producer the run cannot have, and each
// release the run does not publish.
func reportCoverage(w io.Writer, coverage cijobs.Coverage, releases []cijobs.Release) {
	held := func() {
		for _, release := range releases {
			if release.Held != "" {
				fmt.Fprintf(w, "- held: %s is not published. %s\n", release.Name, release.Held)
			}
		}
	}
	outstanding := len(coverage.Suspended) + len(coverage.Blocked)
	if outstanding == 0 {
		fmt.Fprintf(w, "Hosted coverage: all %d hosted tasks are selected.\n", coverage.Selected)
		held()
		return
	}
	defer fmt.Fprintln(w)
	defer held()
	fmt.Fprintf(w, "### Partial hosted coverage\n\n%d of %d hosted tasks are selected; %d are suspended and %d blocked.\n\n",
		coverage.Selected, coverage.Selected+outstanding, len(coverage.Suspended), len(coverage.Blocked))
	suspended := map[string]int{}
	for _, root := range coverage.Suspended {
		suspended[root.Reason]++
	}
	for _, entry := range coverage.Suspensions {
		fmt.Fprintf(w, "- %s (%d tasks outstanding). Owner: %s. Resumes when: %s\n",
			entry.Statement(), suspended[entry.Statement()], entry.Owner, entry.Resume)
	}
	// One line for each producer the run cannot have, with the tasks that
	// wait on it and the path of the first.
	type stop struct {
		producer string
		first    cijobs.Root
		count    int
	}
	var stops []*stop
	byProducer := map[string]*stop{}
	for _, root := range coverage.Blocked {
		producer := root.Path[len(root.Path)-1]
		found, ok := byProducer[producer]
		if !ok {
			found = &stop{producer: producer, first: root}
			byProducer[producer] = found
			stops = append(stops, found)
		}
		found.count++
	}
	const shown = 20
	for index, found := range stops {
		if index == shown {
			fmt.Fprintf(w, "- and %d more missing producers\n", len(stops)-shown)
			break
		}
		fmt.Fprintf(w, "- blocked: %s (%d tasks, such as %s). %s\n", found.producer, found.count, strings.Join(found.first.Path, " → "), found.first.Reason)
	}
}

// listed is jobs as a list a workflow can read: it tells an empty matrix
// from a missing output by "[]".
func listed(jobs []cijobs.Job) []cijobs.Job {
	if jobs == nil {
		return []cijobs.Job{}
	}
	return jobs
}

// writeOutputs writes the plan as a step's outputs, each a matrix or a list
// a workflow reads: each role's jobs, every job's registry share, the sweep
// jobs, the roles whose own checks run, the suspended roles to probe, the
// releases a sweep fetches, and the keys. What each role reproduces is
// the task names its reproduction job resolves, separated by spaces and
// empty for a role with nothing to repeat: that job starts beside the
// role's product jobs, so it reads its share from the plan. The products
// action receives keys in one environment variable. The full JSON exceeds
// Linux's per-string limit, so compress it for transit.
func writeOutputs(output io.Writer, decided hostedPlan) error {
	var text strings.Builder
	shares := map[string]int{}
	for _, job := range decided.Jobs {
		shares[job.Name] = job.RequestsPerMinute
	}
	checks, probes, fetches := decided.Checks, decided.Probes, decided.Fetches
	if checks == nil {
		checks = []cijobs.Host{}
	}
	if probes == nil {
		probes = []cijobs.Probe{}
	}
	if fetches == nil {
		fetches = []cijobs.Fetch{}
	}
	type entry struct {
		name  string
		value any
	}
	entries := []entry{
		{"shares", shares}, {"sweep", listed(decided.Sweep)},
		{"checks", checks}, {"probes", probes}, {"fetches", fetches},
	}
	// Each role's jobs are a matrix of their own, so what follows one role's
	// jobs waits for no other role's. A role without jobs has an empty one.
	for _, host := range cijobs.Roles() {
		own := []cijobs.Job{}
		for _, job := range decided.Jobs {
			if job.Role == host {
				own = append(own, job)
			}
		}
		entries = append(entries, entry{"jobs-" + host, own})
	}
	for _, entry := range entries {
		text.WriteString(entry.name + "=")
		if err := json.NewEncoder(&text).Encode(entry.value); err != nil {
			return err
		}
	}
	for _, host := range cijobs.Roles() {
		if host == role.Linux {
			own := []cijobs.Job{}
			for _, job := range decided.Reproduce {
				if job.Role == host {
					own = append(own, job)
				}
			}
			text.WriteString(cijobs.ReproduceJob(host) + "=")
			if err := json.NewEncoder(&text).Encode(own); err != nil {
				return err
			}
			continue
		}
		tasks := ""
		for _, job := range decided.Reproduce {
			if job.Role == host {
				tasks = job.Tasks
			}
		}
		text.WriteString(cijobs.ReproduceJob(host) + "=" + tasks + "\n")
	}
	text.WriteString("keys=")
	encoded := base64.NewEncoder(base64.StdEncoding, &text)
	compressed := gzip.NewWriter(encoded)
	if err := json.NewEncoder(compressed).Encode(decided.Keys); err != nil {
		return err
	}
	if err := compressed.Close(); err != nil {
		return err
	}
	if err := encoded.Close(); err != nil {
		return err
	}
	text.WriteByte('\n')
	_, err := io.WriteString(output, text.String())
	return err
}

// stepOutputs appends single-line values to the step's outputs.
func stepOutputs(values map[string]string) error {
	file, err := os.OpenFile(os.Getenv("GITHUB_OUTPUT"), os.O_WRONLY|os.O_APPEND, 0)
	if err != nil {
		return fmt.Errorf("open GITHUB_OUTPUT: %w", err)
	}
	for _, name := range slices.Sorted(maps.Keys(values)) {
		if strings.ContainsAny(values[name], "\r\n") {
			return fmt.Errorf("the step output %s spans lines", name)
		}
		if _, err := fmt.Fprintf(file, "%s=%s\n", name, values[name]); err != nil {
			return err
		}
	}
	return file.Close()
}
