// Package check compares a full Swift browser consumer with its Linux build.
package check

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/chromium"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/headless"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/supervise"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wasm"
)

// Comparison runs a single consumer against native frameworks and in Chromium.
type Comparison struct {
	Name, Binary, Source           string
	Native                         []Product
	Target, Configuration, Package string
}

// Product supplies the native module and library for one framework.
type Product struct {
	Name, Module, Library string
	ImportSlot            string
}

func (c Comparison) Task() task.Task {
	name, binary := c.Name, c.Binary
	slots := map[string]string{binary: "wasm"}
	needs := []string{binary}
	for _, p := range c.Native {
		slots[p.Module], slots[p.Library] = p.ImportSlot, "tree"
		needs = append(needs, p.Module, p.Library)
	}
	// The native reference compiles and runs in the compile root, and the
	// browser in a root of its own trees.
	return linuxroot.Compile.Reads(linuxroot.BrowserRun.Reads(task.Task{
		Name: name, Role: role.Linux, Group: "tests", Target: c.Target, Configuration: c.Configuration,
		Needs:  needs,
		Recipe: identity.Module + "/internal/wasm/check", Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			if len(env.Test.Filters)+len(env.Test.Skips) > 0 || env.Test.Repetitions > 1 || env.Test.Trace != "" || env.Test.Seed != 0 {
				return identity.Inputs{}, fmt.Errorf("%s runs one complete browser consumer comparison", name)
			}
			consumed := map[string]string{}
			paths := []string{c.Source, loader}
			if binary == "wasm.app" {
				paths = append(paths, appLoader, bridgeLoader)
				digest, err := env.Digest(binary, "runtime")
				if err != nil {
					return identity.Inputs{}, err
				}
				consumed[binary+":runtime"] = digest
			}
			for producer, slot := range slots {
				digest, err := env.Digest(producer, slot)
				if err != nil {
					return identity.Inputs{}, err
				}
				consumed[producer] = digest
			}
			sources, err := identity.GitSources(ctx, env.Workspace, paths)
			args := []string{c.Target, c.Configuration, c.Package, chromium.Version, chromium.Digest}
			for _, p := range c.Native {
				args = append(args, p.Name)
			}
			return identity.Inputs{Sources: sources, Arguments: args, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			pins, err := wasm.ReadPins(env.Workspace)
			if err != nil {
				return nil, err
			}
			module, err := env.Fetch(ctx, binary, "wasm")
			if err != nil {
				return nil, err
			}
			data, err := os.ReadFile(module)
			if err != nil {
				return nil, err
			}
			abi, err := inspect(data, binary == "wasm.app")
			if err != nil {
				return nil, err
			}
			var runtime []byte
			if binary == "wasm.app" {
				path, err := env.Fetch(ctx, binary, "runtime")
				if err != nil {
					return nil, err
				}
				runtime, err = os.ReadFile(path)
				if err != nil {
					return nil, err
				}
			}
			browser, err := prepareBrowser(ctx, env, dir, data, runtime, appLoader)
			if err != nil {
				return nil, err
			}
			tools, err := linuxroot.Compile.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			tools.Read(env.Workspace).Write(dir)
			var libs []string
			args := []string{"-swift-version", "6", "-O"}
			for _, p := range c.Native {
				path, err := env.Fetch(ctx, p.Module, p.ImportSlot)
				if err != nil {
					return nil, err
				}
				modules := filepath.Join(dir, p.Name)
				if err := archive.Extract(path, modules); err != nil {
					return nil, err
				}
				tree, err := env.Tree(ctx, p.Library)
				if err != nil {
					return nil, err
				}
				lib := filepath.Join(tree, "lib")
				libs = append(libs, lib)
				args = append(args, "-I", modules, "-L", lib, "-l"+p.Name)
			}
			native := filepath.Join(dir, "native")
			command := func(path string, args ...string) process.Command {
				return process.Command{Path: path, Args: args, Dir: env.Workspace, Isolated: true, Root: tools,
					Env: []string{"HOME=" + dir, "PATH=" + linuxroot.SwiftBin + ":/usr/bin", "LD_LIBRARY_PATH=" + strings.Join(libs, ":")}}
			}
			compile := command(linuxroot.SwiftBin+"/swiftc", append(args, c.Source, "-o", native)...)
			if c.Package != "" {
				compile.Args = append(compile.Args, "-package-name", c.Package)
			}
			if binary == "wasm.frame" || binary == "wasm.app" {
				compile.Args = append(compile.Args, "-parse-as-library")
			}
			var reference, actual bytes.Buffer
			err = env.Execute(ctx, []task.Action{
				{Name: name + ".link", Class: task.Link, Command: compile},
				{Name: name + ".native", Class: task.Test, After: []string{name + ".link"}, Func: capture(command(native), &reference)},
				{Name: name + ".browser", Class: task.Test, Func: capture(browser, &actual)},
			})
			if err != nil {
				return nil, err
			}
			outputBytes, err := headless.Result(actual.Bytes())
			if err != nil {
				return nil, err
			}
			if reference.Len() == 0 || !bytes.Equal(reference.Bytes(), outputBytes) {
				return nil, fmt.Errorf("%s consumer mismatch: native %q, Chromium %q", name, reference.String(), outputBytes)
			}
			record, err := json.MarshalIndent(struct {
				Target, Runtime, Swift, Output string
				contract
			}{c.Target, "Chromium " + chromium.Version, pins.Snapshot, string(outputBytes), abi}, "", "  ")
			if err != nil {
				return nil, err
			}
			output := filepath.Join(dir, "record.json")
			return map[string]string{"record": output}, os.WriteFile(output, record, 0644)
		},
	}))
}

func capture(cmd process.Command, output *bytes.Buffer) func(context.Context, io.Writer) error {
	return func(ctx context.Context, log io.Writer) error {
		ctx, cancel := context.WithTimeout(ctx, time.Minute)
		defer cancel()
		runner := supervise.Runner{Grace: time.Second}
		_, err := runner.Run(ctx, cmd, io.MultiWriter(log, output))
		return err
	}
}
