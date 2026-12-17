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

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/supervise"
	"github.com/nucleus-os/nucleus/collider/internal/task"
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
	return task.Task{
		Name: name, Role: role.Linux, Group: "tests", Target: c.Target, Configuration: c.Configuration,
		Needs: needs, Tools: []string{"swift", "libc6-dev"},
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
			args := []string{c.Target, c.Configuration, c.Package, chromium, browserDigest}
			for _, p := range c.Native {
				args = append(args, p.Name)
			}
			return identity.Inputs{Sources: sources, Arguments: args, Consumed: consumed}, err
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
			browser, err := prepareBrowser(ctx, env.Workspace, dir, data, runtime, appLoader)
			if err != nil {
				return nil, err
			}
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
				return process.Command{Path: path, Args: args, Dir: env.Workspace, Isolated: true,
					Env: []string{"HOME=" + dir, "PATH=" + chain.Bin + ":/usr/bin:/bin", "LD_LIBRARY_PATH=" + strings.Join(libs, ":")}}
			}
			compile := command(filepath.Join(chain.Bin, "swiftc"), append(args, c.Source, "-o", native)...)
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
			outputBytes, err := browserResult(actual.Bytes())
			if err != nil {
				return nil, err
			}
			if reference.Len() == 0 || !bytes.Equal(reference.Bytes(), outputBytes) {
				return nil, fmt.Errorf("%s consumer mismatch: native %q, Chromium %q", name, reference.String(), outputBytes)
			}
			record, err := json.MarshalIndent(struct {
				Target, Runtime, Swift, Output string
				contract
			}{c.Target, "Chromium " + chromium, chain.Release, string(outputBytes), abi}, "", "  ")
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
