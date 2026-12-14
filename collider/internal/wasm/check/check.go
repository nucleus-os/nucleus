// Package check compares a standalone Wasm command with its Linux build.
package check

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/supervise"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Comparison runs a single consumer against a native framework and in WasmKit.
type Comparison struct {
	Name, Framework, Source        string
	Binary, Module, Library        string
	Target, Configuration, Package string
}

func (c Comparison) Task() task.Task {
	name, binary, module, library := c.Name, c.Binary, c.Module, c.Library
	slots := map[string]string{binary: "wasm", module: "module", library: "tree"}
	return task.Task{
		Name: name, Role: role.Linux, Group: "tests", Target: c.Target, Configuration: c.Configuration,
		Needs: []string{binary, module, library}, Tools: []string{"swift", "libc6-dev"},
		Recipe: identity.Module + "/internal/wasm/check", Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			if len(env.Test.Filters)+len(env.Test.Skips) > 0 || env.Test.Repetitions > 1 || env.Test.Trace != "" {
				return identity.Inputs{}, fmt.Errorf("%s runs one complete standalone consumer comparison", name)
			}
			consumed := map[string]string{}
			for producer, slot := range slots {
				digest, err := env.Digest(producer, slot)
				if err != nil {
					return identity.Inputs{}, err
				}
				consumed[producer] = digest
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{c.Source})
			return identity.Inputs{Sources: sources, Arguments: []string{c.Target, c.Configuration, c.Framework, c.Package, "wasmkit"}, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			chain, err := role.FindLinuxToolchain(ctx)
			if err != nil {
				return nil, err
			}
			wasm, err := env.Fetch(ctx, binary, "wasm")
			if err != nil {
				return nil, err
			}
			data, err := os.ReadFile(wasm)
			if err != nil {
				return nil, err
			}
			abi, err := inspect(data)
			if err != nil {
				return nil, err
			}
			path, err := env.Fetch(ctx, module, "module")
			if err != nil {
				return nil, err
			}
			modules := filepath.Join(dir, "modules")
			if err := archive.Extract(path, modules); err != nil {
				return nil, err
			}
			tree, err := env.Tree(ctx, library)
			if err != nil {
				return nil, err
			}
			lib := filepath.Join(tree, "lib")
			native := filepath.Join(dir, "native")
			command := func(path string, args ...string) process.Command {
				return process.Command{Path: path, Args: args, Dir: env.Workspace, Isolated: true,
					Env: []string{"HOME=" + dir, "PATH=" + chain.Bin + ":/usr/bin:/bin", "LD_LIBRARY_PATH=" + lib}}
			}
			compile := command(filepath.Join(chain.Bin, "swiftc"),
				"-swift-version", "6", "-O", "-I", modules, "-L", lib, "-l"+c.Framework, c.Source, "-o", native)
			if c.Package != "" {
				compile.Args = append(compile.Args, "-package-name", c.Package)
			}
			var reference, actual bytes.Buffer
			err = env.Execute(ctx, []task.Action{
				{Name: name + ".link", Class: task.Link, Command: compile},
				{Name: name + ".native", Class: task.Test, After: []string{name + ".link"}, Func: capture(command(native), &reference)},
				{Name: name + ".wasm", Class: task.Test, Func: capture(command(filepath.Join(chain.Bin, "wasmkit"), "run", wasm), &actual)},
			})
			if err != nil {
				return nil, err
			}
			if reference.Len() == 0 || !bytes.Equal(reference.Bytes(), actual.Bytes()) {
				return nil, fmt.Errorf("%s consumer mismatch: native %q, WasmKit %q", c.Framework, reference.String(), actual.String())
			}
			record, err := json.MarshalIndent(struct {
				Target, Runtime, Swift, Output string
				contract
			}{c.Target, "wasmkit", chain.Release, actual.String(), abi}, "", "  ")
			if err != nil {
				return nil, err
			}
			output := filepath.Join(dir, "record.json")
			return map[string]string{"record": output}, os.WriteFile(output, record, 0644)
		},
	}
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
