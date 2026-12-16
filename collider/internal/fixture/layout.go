package fixture

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Layout builds the SDK's three layout clients against only the source
// package. Separate scratch directories prevent accidental module reuse.
func Layout(owner, pkg string) task.Task {
	const manifest = "integration-tests/layout/Consumer"
	clients := []string{"LayoutHostConsumer", "LayoutTreeConsumer", "LayoutCombinedConsumer"}
	paths := []string{manifest}
	for _, client := range clients {
		paths = append(paths, consumer+"/Sources/"+client)
	}
	name := "test.layout-consumer." + owner
	return task.Task{
		Name: name, Role: owner, Needs: []string{pkg}, Recipe: recipe,
		Outputs: []string{"record"}, Tools: []string{"swift"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(pkg, "package")
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, paths)
			return identity.Inputs{Sources: sources, Consumed: map[string]string{"package": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			snapshot, err := env.Fetch(ctx, pkg, "package")
			if err != nil {
				return nil, err
			}
			if err := archive.Extract(snapshot, filepath.Join(dir, "Aufbau")); err != nil {
				return nil, err
			}
			work := filepath.Join(dir, "client")
			for i, path := range paths {
				dest := work
				if i > 0 {
					dest = filepath.Join(work, "Sources", clients[i-1])
				}
				if err := os.CopyFS(dest, os.DirFS(filepath.Join(env.Workspace, path))); err != nil {
					return nil, err
				}
			}
			swift, err := exec.LookPath("swift")
			if err != nil {
				return nil, err
			}
			vars := []string{"HOME=" + dir, "PATH=" + filepath.Dir(swift) + ":/usr/bin:/bin"}
			if dev := os.Getenv("DEVELOPER_DIR"); dev != "" {
				vars = append(vars, "DEVELOPER_DIR="+dev)
			}
			var geometry []byte
			for _, client := range clients {
				scratch := filepath.Join(dir, client)
				action := name + "." + client
				command := process.Command{Path: swift, Dir: work, Env: vars, Isolated: owner == role.Linux,
					Args: []string{"build", "--product", client, "--scratch-path", scratch, "--disable-dependency-cache"}}
				if err := env.Execute(ctx, []task.Action{
					{Name: action + ".build", Class: task.Compile, Exclusive: true, Command: command},
					{Name: action + ".run", Class: task.Test, After: []string{action + ".build"}, Func: func(ctx context.Context, log io.Writer) error {
						executable, err := checkLayoutLink(scratch, client)
						if err != nil {
							return err
						}
						run := exec.CommandContext(ctx, executable)
						if owner == role.Linux {
							run = process.Isolated(ctx, executable)
							run.Env = append(slices.Clone(vars), "LD_DEBUG=libs")
						} else {
							run.Env = append(slices.Clone(vars), "DYLD_PRINT_LIBRARIES=1")
						}
						run.Dir, run.Stderr = work, log
						output, err := run.Output()
						if err != nil {
							return err
						}
						switch client {
						case "LayoutHostConsumer":
							geometry = output
						case "LayoutTreeConsumer":
							if len(geometry) == 0 || !bytes.Equal(output, geometry) {
								return fmt.Errorf("different host and tree results: %q vs %q", geometry, output)
							}
						}
						return nil
					}},
				}); err != nil {
					return nil, err
				}
			}
			record := filepath.Join(dir, "geometry")
			return map[string]string{"record": record}, os.WriteFile(record, geometry, 0644)
		},
	}
}

// Each compilation emits a module and a linker input list. Inspect the
// intermediates as well as the executable to catch an unneeded dependency
// even if dead stripping would eliminate all of its symbols.
func checkLayoutLink(scratch, client string) (string, error) {
	want := []string{"AufbauCore"}
	if client != "LayoutHostConsumer" {
		want = append(want, "Aufbau")
	}
	slices.Sort(want)
	var lists []string
	err := filepath.WalkDir(filepath.Join(scratch, "out", "Intermediates.noindex"), func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if filepath.Ext(path) == ".LinkFileList" {
			data, err := os.ReadFile(path)
			if err != nil {
				return err
			}
			if len(bytes.TrimSpace(data)) == 0 {
				return fmt.Errorf("empty linker inputs for %s", path)
			}
			lists = append(lists, strings.TrimSuffix(d.Name(), ".LinkFileList"))
		}
		return nil
	})
	if err != nil {
		return "", err
	}
	matches, err := filepath.Glob(filepath.Join(scratch, "out", "Products", "*", client))
	if err != nil || len(matches) != 1 {
		return "", fmt.Errorf("expected one %s executable, found %v", client, matches)
	}
	files, err := filepath.Glob(filepath.Join(filepath.Dir(matches[0]), "*.swiftmodule"))
	if err != nil {
		return "", err
	}
	var modules []string
	for _, file := range files {
		modules = append(modules, strings.TrimSuffix(filepath.Base(file), ".swiftmodule"))
	}
	slices.Sort(lists)
	if !slices.Equal(modules, want) || !slices.Equal(lists, append(slices.Clone(want), client)) {
		return "", fmt.Errorf("%s compiled %v and linked %v, want %v", client, modules, lists, want)
	}
	return matches[0], nil
}
