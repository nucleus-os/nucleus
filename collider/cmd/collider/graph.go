package main

import (
	"encoding/json"
	"fmt"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/modules"
	"github.com/spf13/cobra"
)

func graphCommand() *cobra.Command {
	var platform string
	var jsonOutput bool
	cmd := &cobra.Command{
		Use: "graph MODULE [DEPENDENCY]", Short: "Show direct dependencies, affected roots and shortest paths for a target",
		Long: "Inspect the declared closure on a target, including public frameworks, native dependencies, link units and runtime helpers. Supply a dependency to explain one path. Use plan and explain for the actual task keys and selected test lanes.",
		Args: cobra.RangeArgs(1, 2),
		RunE: func(cmd *cobra.Command, args []string) error {
			r, err := modules.Describe(catalog.Graph(), framework.Platform(platform), args[0])
			if err != nil {
				return err
			}
			if len(args) > 1 {
				path := r.Paths[args[1]]
				if path == nil {
					return fmt.Errorf("%s on %s does not reach %s", r.Root, platform, args[1])
				}
				r.Paths = map[string][]string{args[1]: path}
			}
			out := cmd.OutOrStdout()
			if jsonOutput {
				return json.NewEncoder(out).Encode(r)
			}
			fmt.Fprintf(out, "%s on %s, %d modules\nProducts  %s\nValidation roots  %s\n", r.Root, platform, len(r.Modules), strings.Join(r.Products, ", "), strings.Join(r.Validation, ", "))
			path := []string{r.Root}
			if len(args) > 1 {
				path = r.Paths[args[1]]
			}
			nodes := map[string]modules.Node{}
			for _, n := range r.Modules {
				nodes[n.Name] = n
			}
			for i, name := range path {
				n := nodes[name]
				fmt.Fprintf(out, "%s  %s  %s", name, n.Domain, n.Owner)
				if n.Public {
					fmt.Fprint(out, "  public")
				}
				if n.Native {
					fmt.Fprint(out, "  native")
				}
				if n.Unit != "" {
					fmt.Fprintf(out, "  unit %s", n.Unit)
				}
				fmt.Fprintln(out)
				for _, e := range n.Direct {
					if len(args) > 1 && (i+1 == len(path) || e.Name != path[i+1]) {
						continue
					}
					fmt.Fprintf(out, "  %s -> %s", e.Use, e.Name)
					if x := e.Migration; x != nil {
						fmt.Fprintf(out, "  (phase %d, %s)", x.Phase, x.Reason)
					}
					fmt.Fprintln(out)
				}
			}
			return nil
		},
	}
	cmd.Flags().StringVar(&platform, "platform", "linux", "Target platform (linux, macos, android)")
	cmd.Flags().BoolVar(&jsonOutput, "json", false, "Emit the closure, direct edges and paths as JSON")
	return cmd
}
