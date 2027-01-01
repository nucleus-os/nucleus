// Package webcheck runs applications that check what the browser SDK draws: it
// builds each as an outside application against the SDK and runs it in Chrome,
// where the page hands it the canvas's pixels.
package webcheck

import (
	"context"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowrun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkfixture"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webapp"
)

// Check is an application that reports what it found to the page.
type Check struct {
	Name string
	// Package is its Swift package, with one target.
	Package string
	// Shared are the directories and files that it takes from elsewhere in the
	// checkout, by where they go in the package.
	Shared map[string]string
}

// The page's side of every check: what an application asks of it, and how the
// result reaches Collider.
const (
	bindings = "integration-tests/browser/bindings.js"
	probe    = "integration-tests/browser/probe.js"
)

const view = "integration-tests/gpu-view/Shaders/view.slang"

const startup = "web.threads.startup"

// Startup exercises the shipped loader on a physical desktop. Select it
// explicitly so headless CI cannot provide timing evidence.
func Startup() task.Task {
	t := Check{Name: startup, Package: "integration-tests/browser/Startup"}.task()
	t.Measures = true
	t.Hardware += " and an active physical Wayland display"
	return t
}

func (c Check) script() string {
	if c.Name == startup {
		return "integration-tests/browser/startup.js"
	}
	return probe
}

// Checks are the browser's.
var Checks = []Check{
	// GPU views, drawn by the renderer and shaders of every platform's check.
	// The shader build makes one entry point from each file, named as the file.
	{Name: "test.gpu-view.web.linux-x86_64", Package: "integration-tests/gpu-view/Web", Shared: map[string]string{
		"Sources/WebGPUViewCheck/Scenes":                     "integration-tests/gpu-view/Sources/GPUViewScenes",
		"Sources/WebGPUViewCheck/Shaders/fillVertex.slang":   view,
		"Sources/WebGPUViewCheck/Shaders/fillFragment.slang": view,
	}},
	// What the window's renderer composes.
	{Name: "test.rendering.web.linux-x86_64", Package: "integration-tests/rendering/Web"},
}

// Tasks are the lanes of Checks.
func Tasks() []task.Task {
	var tasks []task.Task
	for _, check := range Checks {
		tasks = append(tasks, check.task())
	}
	return tasks
}

// files are what the package gets, by where it goes in it.
func (c Check) files() map[string]string {
	if c.Name == startup {
		return nil
	}
	files := map[string]string{"Web/bindings.js": bindings}
	maps.Copy(files, c.Shared)
	return files
}

func (c Check) task() task.Task {
	return task.Task{
		Name: c.Name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release",
		Recipe: identity.Module + "/internal/webcheck", Needs: []string{webapp.Distribution}, Outputs: []string{"record"},
		Hardware: "Chrome or Chromium with hardware WebGPU",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			paths, arguments := []string{c.Package, c.script()}, []string{}
			files := c.files()
			for _, to := range slices.Sorted(maps.Keys(files)) {
				paths = append(paths, files[to])
				arguments = append(arguments, to, files[to])
			}
			slices.Sort(paths)
			sources, err := identity.GitSources(ctx, env.Workspace, slices.Compact(paths))
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(webapp.Distribution, "tree")
			return identity.Inputs{Sources: sources, Arguments: arguments, Consumed: map[string]string{webapp.Distribution: digest}}, err
		},
		Run: c.run,
	}
}

func (c Check) run(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	sdk, err := env.Tree(ctx, webapp.Distribution)
	if err != nil {
		return nil, err
	}
	project, scratch := filepath.Join(dir, "project"), filepath.Join(dir, "tmp")
	if err := os.CopyFS(project, os.DirFS(filepath.Join(env.Workspace, c.Package))); err != nil {
		return nil, err
	}
	if err := os.Mkdir(scratch, 0755); err != nil {
		return nil, err
	}
	for to, from := range c.files() {
		if err := place(filepath.Join(env.Workspace, from), filepath.Join(project, to)); err != nil {
			return nil, err
		}
	}
	if err := sdkfixture.Lock(project, sdkfixture.Version, sdkfixture.Revision); err != nil {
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
		Name: c.Name + ".build", Class: task.Compile, Command: process.Command{
			Path: "/usr/bin/python3", Dir: project, Env: append(environment, "TMPDIR="+scratch),
			Args: []string{filepath.Join(sdk, "build.py"), "--output", site, "--sdk-version", sdkfixture.Version, "--sdk-revision", sdkfixture.Revision},
		},
	}}); err != nil {
		return nil, err
	}
	script, err := os.ReadFile(filepath.Join(env.Workspace, c.script()))
	if err != nil {
		return nil, err
	}
	run := bitmeadowrun.Probe
	if c.Name == startup {
		run = bitmeadowrun.MeasureWeb
	}
	var data []byte
	if err := env.Execute(ctx, []task.Action{{
		Name: c.Name + ".browser", Class: task.Test,
		Func: func(ctx context.Context, log io.Writer) error {
			var err error
			data, err = run(ctx, site, string(script))
			return err
		},
	}}); err != nil {
		return nil, err
	}
	if c.Name != startup {
		data = []byte("passed\n")
	}
	record := filepath.Join(dir, "passed")
	return map[string]string{"record": record}, os.WriteFile(record, data, 0644)
}

// place copies the file or directory at from, making the directories above to.
func place(from, to string) error {
	info, err := os.Stat(from)
	if err != nil {
		return err
	}
	if info.IsDir() {
		return os.CopyFS(to, os.DirFS(from))
	}
	data, err := os.ReadFile(from)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(to), 0755); err != nil {
		return err
	}
	return os.WriteFile(to, data, 0644)
}
