// Package webconsumer builds and runs a browser application against the
// finished Web package, as a developer does with the Nucleus CLI.
package webconsumer

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusrun"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const fixture = "integration-tests/web-client"

var requirement = regexp.MustCompile(`exact: "[0-9.]+"`)

// Consumer installs the finished package, which the task pkg assembles, from
// the commit of a repository that carries it, builds Counter with it, and
// requires its first frame in headless Chrome. No GPU is needed.
func Consumer(name, pkg string) task.Task {
	return task.Task{
		Name: name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release",
		Recipe: identity.Module + "/internal/webconsumer", Needs: []string{pkg}, Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{fixture})
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(pkg, "release")
			return identity.Inputs{Sources: sources, Consumed: map[string]string{"release": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			finished, err := env.Fetch(ctx, pkg, "release")
			if err != nil {
				return nil, err
			}
			staged, err := sdkrepo.Stage(ctx, finished, filepath.Join(directory, "sdk"), filepath.Join(directory, "cache"))
			if err != nil {
				return nil, err
			}
			if len(staged.Installed) != 1 {
				return nil, fmt.Errorf("%s carries %d downloads for the Nucleus CLI, not one", pkg, len(staged.Installed))
			}
			project := filepath.Join(directory, "project")
			if err := os.CopyFS(project, os.DirFS(filepath.Join(env.Workspace, fixture))); err != nil {
				return nil, err
			}
			if err := selectStaged(ctx, project, staged); err != nil {
				return nil, err
			}
			site := filepath.Join(directory, "site")
			if _, err := nucleusbuild.BuildWeb(ctx, project, site, filepath.Join(staged.Directory, staged.Installed[0].Name)); err != nil {
				return nil, err
			}
			capture := filepath.Join(directory, "frame.png")
			if err := nucleusrun.CheckWebInSoftware(ctx, site, capture); err != nil {
				return nil, err
			}
			if err := drew(capture); err != nil {
				return nil, err
			}
			record := filepath.Join(directory, "record")
			return map[string]string{"record": record}, os.WriteFile(record, []byte("passed\n"), 0644)
		},
	}
}

// selectStaged leaves the project as SwiftPM does once it resolves the
// staged version: required, checked out, and named in the lockfile. The Web package
// alone has no manifest for SwiftPM to resolve, because no SwiftPM target is
// the browser's.
func selectStaged(ctx context.Context, project string, staged sdkrepo.Staged) error {
	manifest := filepath.Join(project, "Package.swift")
	text, err := os.ReadFile(manifest)
	if err != nil {
		return err
	}
	if len(requirement.FindAll(text, -1)) != 1 {
		return fmt.Errorf("%s does not require one exact SDK version", fixture)
	}
	if err := os.WriteFile(manifest, requirement.ReplaceAll(text, []byte(`exact: "`+staged.Version+`"`)), 0644); err != nil {
		return err
	}
	repository := strings.TrimPrefix(staged.Mirror, "file://")
	checkout := filepath.Join(project, ".build", "checkouts", "nucleus-sdk")
	if out, err := exec.CommandContext(ctx, "git", "clone", "--quiet", "--branch", staged.Version, repository, checkout).CombinedOutput(); err != nil {
		return fmt.Errorf("check out the staged SDK: %w: %s", err, out)
	}
	commit, err := exec.CommandContext(ctx, "git", "-C", checkout, "rev-parse", "HEAD").Output()
	if err != nil {
		return err
	}
	lock, err := json.Marshal(map[string]any{
		"version": 3,
		"pins": []any{map[string]any{
			"identity": "nucleus-sdk", "kind": "remoteSourceControl", "location": "https://github.com/" + sdk.Repository,
			"state": map[string]string{"revision": string(bytes.TrimSpace(commit)), "version": staged.Version},
		}},
	})
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(project, "Package.resolved"), lock, 0644)
}

// drew requires a frame that is not one flat color.
func drew(path string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	frame, err := png.Decode(file)
	if err != nil {
		return err
	}
	if flat(frame) {
		return fmt.Errorf("the application presented a frame of one color")
	}
	return nil
}

func flat(frame image.Image) bool {
	bounds := frame.Bounds()
	first := frame.At(bounds.Min.X, bounds.Min.Y)
	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			if frame.At(x, y) != first {
				return false
			}
		}
	}
	return true
}
