// Package fixture builds and runs the integration fixtures that consume
// Nucleus as a third party does.
package fixture

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/fixture"

const (
	consumer = "integration-tests/sdk-consumer"
	sdkURL   = "https://github.com/nucleus-os/nucleus-sdk"
)

// Record is the passing result of a fixture run.
type Record struct {
	Fixture  string   `json:"fixture"`
	Snapshot string   `json:"snapshot"`
	Ran      []string `json:"ran"`
}

// MacOSConsumer resolves the SDK snapshot that export produces as the
// published package, builds the consumer fixture against it, and runs the
// engine client, which loads the Metal library SwiftPM compiled from the SDK.
func MacOSConsumer(name, export string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.MacOS,
		Needs:   []string{export},
		Recipe:  recipe,
		Outputs: []string{"record"},
		Tools:   []string{"swift"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			snapshot, err := env.Digest(export, "snapshot")
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{consumer})
			return identity.Inputs{Sources: sources, Consumed: map[string]string{"snapshot": snapshot}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			snapshot, err := env.Fetch(ctx, export, "snapshot")
			if err != nil {
				return nil, err
			}
			repository := filepath.Join(directory, "sdk")
			if _, err := sdkrepo.Materialize(ctx, snapshot, repository); err != nil {
				return nil, err
			}
			work := filepath.Join(directory, "consumer")
			if err := os.CopyFS(work, os.DirFS(filepath.Join(env.Workspace, consumer))); err != nil {
				return nil, err
			}
			// SwiftPM clones the mirror with git from PATH. The consumer
			// resolves as a fresh machine does: the account's fingerprint store
			// and repository cache take no part.
			variables := []string{"PATH=/usr/bin:/bin", "HOME=" + directory}
			if developer, ok := os.LookupEnv("DEVELOPER_DIR"); ok {
				variables = append(variables, "DEVELOPER_DIR="+developer)
			}
			state := filepath.Join(directory, "swiftpm-state")
			isolation := []string{"--security-path", filepath.Join(state, "security"), "--cache-path", filepath.Join(state, "cache")}
			swift := func(args ...string) process.Command {
				return process.Command{Path: "/usr/bin/swift", Args: args, Dir: work, Env: variables}
			}
			mirror := (&url.URL{Scheme: "file", Path: filepath.Join(repository, "nucleus-sdk.git")}).String()
			err = env.Execute(ctx, []task.Action{
				{Name: name + ".mirror", Command: swift("package", "config", "set-mirror", "--original", sdkURL, "--mirror", mirror)},
				{
					Name: name + ".build", After: []string{name + ".mirror"}, Exclusive: true,
					Command: swift(append([]string{"build", "--disable-dependency-cache"}, isolation...)...),
				},
				{
					Name: name + ".run", After: []string{name + ".build"},
					Command: swift(append(append([]string{"run", "--skip-build"}, isolation...), "EngineConsumer")...),
				},
			})
			if err != nil {
				return nil, err
			}
			digest, err := env.Digest(export, "snapshot")
			if err != nil {
				return nil, err
			}
			record, err := json.Marshal(Record{Fixture: consumer, Snapshot: digest, Ran: []string{"EngineConsumer"}})
			if err != nil {
				return nil, fmt.Errorf("encode the fixture record: %w", err)
			}
			path := filepath.Join(directory, "record")
			return map[string]string{"record": path}, os.WriteFile(path, record, 0644)
		},
	}
}
