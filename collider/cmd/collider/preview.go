package main

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"

	"github.com/spf13/cobra"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
)

// previewCommand finds what a preview of a pull request publishes.
func previewCommand() *cobra.Command {
	var name string
	var githubOutput bool
	command := &cobra.Command{
		Use:   "preview PULL-REQUEST",
		Short: "Find the packages a pull request's run joined, for a preview of the SDK",
		Long: "Require an open pull request from a branch of this repository whose newest " +
			"commit has a finished run that joined its platforms' packages, and print " +
			"the run, the commit and the preview's name. The name comes from the " +
			"branch's last part unless --name gives one. A pull request from a fork " +
			"becomes no preview. Nothing is published.",
		Args: cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			number, err := strconv.Atoi(args[0])
			if err != nil || number <= 0 {
				return fmt.Errorf("%q is no pull request's number", args[0])
			}
			client := cirun.ReadClient(secrets.coverage)
			pull, err := cirun.PullRequest(cmd.Context(), client, number)
			if err != nil {
				return err
			}
			if name == "" {
				if name = previewName(pull.Branch); name == "" {
					return fmt.Errorf("the branch %q gives a preview no name: use --name", pull.Branch)
				}
			}
			run, err := cirun.Joined(cmd.Context(), client, pull)
			if err != nil {
				return err
			}
			if err := printJSON(cmd, map[string]any{"pullRequest": number, "revision": pull.Head, "run": run.ID, "url": run.URL, "name": name}); err != nil || !githubOutput {
				return err
			}
			return stepOutputs(map[string]string{"run": strconv.FormatInt(run.ID, 10), "revision": pull.Head, "name": name})
		},
	}
	command.Flags().StringVar(&name, "name", "", "What the preview is called, in lowercase letters, digits and hyphens")
	command.Flags().BoolVar(&githubOutput, "github-output", false, "Also write this step's outputs: the run, the commit and the name")
	return command
}

var unnameable = regexp.MustCompile(`[^0-9a-z]+`)

// previewName is the name a branch gives its previews, which is one part of
// a version and starts with a letter, or none.
func previewName(branch string) string {
	name := branch[strings.LastIndex(branch, "/")+1:]
	name = unnameable.ReplaceAllString(strings.ToLower(name), "-")
	name = strings.TrimLeft(name, "-0123456789")
	if len(name) > 40 {
		name = name[:40]
	}
	return strings.TrimRight(name, "-")
}
