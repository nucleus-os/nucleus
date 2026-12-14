package fixture_test

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/fixture"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// The KMS lane re-execs its planner to install Collider's socket filter.
func TestMain(m *testing.M) {
	if len(os.Args) > 1 && os.Args[1] == process.SocketFilterArgument {
		fmt.Fprintln(os.Stderr, process.RunSocketFiltered(os.Args[2:]))
		os.Exit(127)
	}
	os.Exit(m.Run())
}

// Specialize the existing KMS lane for one local run. The private exchange
// directory enters its key so an old pass cannot satisfy a capture request.
// Neither the shipped catalog nor the seat lane acquires a Proton dependency.
func TestWindowsSession(t *testing.T) {
	if os.Getenv("NUCLEUS_WINDOWS_SESSION") != "1" {
		t.Skip("optional Xwayland presentation comparison")
	}
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	exchange := t.TempDir()
	cmd, digest, proton := fixture.WindowsPanel(t, exchange)
	t.Logf("PE SHA-256 %s", digest)
	descriptor, err := json.Marshal(map[string]any{
		"directory": exchange, "arguments": cmd.Args[1:], "environment": cmd.Env,
	})
	if err != nil {
		t.Fatal(err)
	}
	const name = "test.session-kms.linux-x86_64"
	tasks := catalog.Tasks(framework.Release)
	for i := range tasks {
		lane := &tasks[i]
		if lane.Name != name {
			continue
		}
		inputs, run := lane.Inputs, lane.Run
		lane.Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			key, err := inputs(ctx, env)
			key.Arguments = append(key.Arguments, "windows-panel", digest, proton, exchange)
			return key, err
		}
		lane.Run = func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			local := *env
			local.Execute = func(ctx context.Context, actions []task.Action) error {
				for i := range actions {
					command := &actions[i].Command
					command.Env = append(command.Env, "NUCLEUS_WINDOWS_PANEL="+string(descriptor))
				}
				return env.Execute(ctx, actions)
			}
			return run(ctx, &local, dir)
		}
	}
	repo, err := product.OpenRepository("ghcr.io/nucleus-os/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	verifier, err := product.NewVerifier("")
	if err != nil {
		t.Fatal(err)
	}
	session, err := plan.Run(t.Context(), plan.Options{
		Workspace: workspace, Log: os.Stderr, Repository: repo, Verifier: verifier,
		Test: task.TestSelection{Filters: []string{"windowsGraphiteThroughXwayland"}},
	}, tasks, []string{name})
	if session != nil {
		defer session.Close()
	}
	if err != nil {
		t.Fatal(err)
	}
	report, err := os.ReadFile(filepath.Join(exchange, "verified"))
	if err != nil {
		t.Fatal(err)
	}
	t.Log(string(report))
}
