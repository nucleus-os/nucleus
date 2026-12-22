// Package webgpuview draws GPU views in a real browser: it builds the check
// as an outside application against the browser SDK and runs it in Chrome.
package webgpuview

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusrun"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webapp"
)

const (
	Name    = "test.gpu-view.web.linux-x86_64"
	fixture = "integration-tests/gpu-view/Web"
	// The renderer and shaders every platform's check draws with.
	scenes  = "integration-tests/gpu-view/Sources/GPUViewScenes"
	shaders = "integration-tests/gpu-view/Shaders/view.slang"
	target  = "Sources/WebGPUViewCheck"
	// The check depends on a version no release has, pinned to no commit.
	version  = "0.0.0"
	revision = "0000000000000000000000000000000000000000"
)

// The shader build makes one entry point from each file, named as the file.
var entries = []string{"fillVertex", "fillFragment"}

func Task() task.Task {
	return task.Task{
		Name: Name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release",
		Recipe: identity.Module + "/internal/webgpuview", Needs: []string{webapp.Distribution}, Outputs: []string{"record"},
		Hardware: "Chrome or Chromium with hardware WebGPU",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{fixture, scenes, shaders})
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(webapp.Distribution, "tree")
			return identity.Inputs{Sources: sources, Arguments: entries, Consumed: map[string]string{webapp.Distribution: digest}}, err
		},
		Run: run,
	}
}

func run(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	sdk, err := env.Tree(ctx, webapp.Distribution)
	if err != nil {
		return nil, err
	}
	project, scratch := filepath.Join(dir, "project"), filepath.Join(dir, "tmp")
	if err := os.CopyFS(project, os.DirFS(filepath.Join(env.Workspace, fixture))); err != nil {
		return nil, err
	}
	if err := os.CopyFS(filepath.Join(project, target, "Scenes"), os.DirFS(filepath.Join(env.Workspace, scenes))); err != nil {
		return nil, err
	}
	source, err := os.ReadFile(filepath.Join(env.Workspace, shaders))
	if err != nil {
		return nil, err
	}
	for _, path := range []string{scratch, filepath.Join(project, target, "Shaders")} {
		if err := os.Mkdir(path, 0755); err != nil {
			return nil, err
		}
	}
	for _, entry := range entries {
		if err := os.WriteFile(filepath.Join(project, target, "Shaders", entry+".slang"), source, 0644); err != nil {
			return nil, err
		}
	}
	lock := fmt.Sprintf(`{"pins":[{"identity":"nucleus-sdk","kind":"remoteSourceControl",`+
		`"location":"https://github.com/nucleus-os/nucleus-sdk","state":{"revision":%q,"version":%q}}],"version":3}`, revision, version)
	if err := os.WriteFile(filepath.Join(project, "Package.resolved"), []byte(lock), 0644); err != nil {
		return nil, err
	}
	site := filepath.Join(dir, "site")
	var environment []string
	for _, item := range os.Environ() {
		if !strings.HasPrefix(item, "TMPDIR=") {
			environment = append(environment, item)
		}
	}
	if err := env.Execute(ctx, []task.Action{{
		Name: Name + ".build", Class: task.Compile, Command: process.Command{
			Path: "/usr/bin/python3", Dir: project, Env: append(environment, "TMPDIR="+scratch),
			Args: []string{filepath.Join(sdk, "build.py"), "--output", site, "--sdk-version", version, "--sdk-revision", revision},
		},
	}}); err != nil {
		return nil, err
	}
	probe, err := os.ReadFile(filepath.Join(env.Workspace, fixture, "probe.js"))
	if err != nil {
		return nil, err
	}
	if err := nucleusrun.Probe(ctx, site, string(probe)); err != nil {
		return nil, err
	}
	record := filepath.Join(dir, "passed")
	return map[string]string{"record": record}, os.WriteFile(record, []byte("passed\n"), 0644)
}
