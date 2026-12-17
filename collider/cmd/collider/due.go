package main

import (
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"os"
	"slices"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cijobs"
)

// due is what collider ci due decides for one role: what it repeats now,
// and each release it repeats nothing of yet.
type due struct {
	Role    string   `json:"role"`
	Tasks   []string `json:"tasks"`
	Waiting []string `json:"waiting"`
}

// dueCommand names what a role reproduces once its own jobs have ended.
func dueCommand() *cobra.Command {
	var trustedRoot string
	var githubOutput bool
	command := &cobra.Command{
		Use:   "due ROLE",
		Short: "Name what a role reproduces once its own jobs have ended",
		Long: "Plan every hosted task again and print what a role repeats now for the " +
			"releases the run may publish: each input the role runs whose reproduction " +
			"the protected store does not record. A release is due on a role once every " +
			"task it requires that the role runs has a product under the key this " +
			"revision derives. A job of the role that failed leaves its releases " +
			"unrepeated there, and what another role runs holds nothing back, so a " +
			"role's reproduction waits for no other role. Print each release that is not " +
			"due with the first task it lacks.",
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			host := args[0]
			if _, hosted := cijobs.Runners[host]; !hosted {
				return fmt.Errorf("no hosted runner has role %q", host)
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
			// Each stored input the role runs is asked about once, however
			// many releases read it.
			var inputs []string
			for _, release := range releases {
				if release.Held != "" {
					continue
				}
				for _, name := range release.Inputs {
					if _, stored := hosted.stored(name); stored && hosted.selection.Host(name) == host && !slices.Contains(inputs, name) {
						inputs = append(inputs, name)
					}
				}
			}
			records, err := hosted.reproductions(cmd.Context(), inputs)
			if err != nil {
				return err
			}
			proven, recorded := make(map[string]bool, len(records)), 0
			for name, record := range records {
				if proven[name] = record != ""; proven[name] {
					recorded++
				}
			}
			decided := due{Role: host, Tasks: []string{}, Waiting: []string{}}
			tasks, waiting := hosted.selection.Due(releases, host, proven)
			decided.Tasks, decided.Waiting = append(decided.Tasks, tasks...), append(decided.Waiting, waiting...)
			if err := summarize(cmd.ErrOrStderr(), func(w io.Writer) {
				fmt.Fprintf(w, "## Reproduction on %s\n\n", host)
				fmt.Fprintf(w, "%d products to repeat, %d already recorded.\n", len(decided.Tasks), recorded)
				for _, reason := range decided.Waiting {
					fmt.Fprintf(w, "- not due, %s\n", reason)
				}
				fmt.Fprintln(w)
			}); err != nil {
				return err
			}
			encoder := json.NewEncoder(cmd.OutOrStdout())
			encoder.SetIndent("", "  ")
			if err := encoder.Encode(decided); err != nil || !githubOutput {
				return err
			}
			return stepOutputs(map[string]string{"tasks": strings.Join(decided.Tasks, " ")})
		},
	}
	flags := command.Flags()
	flags.StringVar(&trustedRoot, "trusted-root", "", "Local Sigstore trusted root JSON (default: public-good TUF root)")
	flags.BoolVar(&githubOutput, "github-output", false, "Also write the tasks, separated by spaces, as this step's tasks output")
	return command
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
