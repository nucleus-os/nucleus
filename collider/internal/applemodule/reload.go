// Package applemodule builds host Swift modules for macOS release libraries.
package applemodule

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Attach annotates only the local release catalog. Never substitute a program,
// a test runner or a module from another Swift package.
func Attach(tasks []task.Task, build framework.Build) {
	byName := map[string]*task.Task{}
	for i := range tasks {
		byName[tasks[i].Name] = &tasks[i]
	}
	for _, module := range build.Graph.Modules {
		if module.Package != "" {
			continue
		}
		name := module.Name
		if module.Kind == framework.TestSuite || module.Kind == framework.Executable {
			if program := byName[build.ProductTask(name)]; program != nil {
				for _, need := range program.Needs {
					if objects := byName[need]; objects != nil && slices.Contains(objects.Outputs, "objects") {
						objects.TestableImports = func(workspace string) ([]string, error) {
							return testable(filepath.Join(workspace, module.Path))
						}
					}
				}
			}
			continue
		}
		compile := byName[build.CompileTask(name)]
		if compile == nil {
			continue
		}
		compile.Apple = &task.AppleFramework{Module: name}
		if module.Kind == framework.Library {
			compile.Apple.Reload = reload(build, module)
		}
		unit := module.Unit
		if unit == "" {
			unit = name
		}
		if link := byName[build.LinkTask(unit)]; link != nil {
			link.Apple = &task.AppleFramework{}
		}
	}
}

// Conservative across conditional imports. Testable access requires
// declarations which are never serialized in a package interface.
var testableImport = regexp.MustCompile(`@testable\s+import\s+([A-Za-z_][A-Za-z_0-9]*)`)

func testable(root string) ([]string, error) {
	var names []string
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() || !strings.HasSuffix(path, ".swift") {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		for _, match := range testableImport.FindAllSubmatch(data, -1) {
			names = append(names, string(match[1]))
		}
		return nil
	})
	return names, err
}

func reload(build framework.Build, module framework.Module) *task.Task {
	name := build.CompileTask(module.Name)
	deps := build.CompileDependencies(module)
	slot := func(dep string) string {
		if build.Graph.Module(dep).Kind == framework.Library {
			return "module"
		}
		return "interface"
	}
	return &task.Task{
		Name: name, Role: role.MacOS, Recipe: identity.Module + "/internal/applemodule",
		Tools: build.RequiredTools(), Outputs: []string{"module"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			for _, dep := range deps {
				key := slot(dep)
				if key == "module" && build.Graph.Module(dep).Package == "" {
					key = "contract"
				}
				if err := framework.Consume(env, consumed, key, build.CompileTask(dep)); err != nil {
					return identity.Inputs{}, err
				}
			}
			return identity.Inputs{Arguments: []string{module.Name}, Consumed: consumed}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			root := filepath.Join(directory, "reload")
			out := filepath.Join(root, "module")
			if err := os.MkdirAll(out, 0755); err != nil {
				return nil, err
			}
			extract := func(producer, slot, path string) error {
				tree, err := env.Fetch(ctx, producer, slot)
				if err != nil {
					return err
				}
				return archive.Extract(tree, path)
			}

			// The frontend of the Xcode this host builds with runs by path
			// under a profile that shows the interface where the account
			// keeps it and writes the cache the reloads share.
			xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
			if err != nil {
				return nil, err
			}
			confined, variables, err := xcode.Action(directory)
			if err != nil {
				return nil, err
			}
			cache := filepath.Join(filepath.Dir(directory), "apple-module-cache")
			if err := os.MkdirAll(cache, 0755); err != nil {
				return nil, err
			}
			confined.Read(env.PackageInterface).Write(cache)
			frontend, err := xcode.Tool("swift-frontend")
			if err != nil {
				return nil, err
			}
			args := []string{"-compile-module-from-interface",
				"-target", macroot.Target, "-sdk", xcode.SDK, "-experimental-package-interface-load",
				"-package-name", "Bitmeadow", "-module-name", module.Name,
				"-module-cache-path", cache}
			for _, dep := range deps {
				path := filepath.Join(root, dep)
				if err := extract(build.CompileTask(dep), slot(dep), path); err != nil {
					return nil, err
				}
				args = append(args, "-I", path)
			}
			args = append(args, filepath.Join(env.PackageInterface, module.Name+".package.swiftinterface"),
				"-o", filepath.Join(out, module.Name+".swiftmodule"))
			var rejected error
			action := task.Action{Name: name + ".reload", Class: task.Compile, Func: func(ctx context.Context, log io.Writer) error {
				cmd := process.Command{Path: frontend, Args: args, Dir: root, Env: variables, Isolated: true, Root: confined}.Exec()
				var diagnostic bytes.Buffer
				cmd.Stdout, cmd.Stderr = log, io.MultiWriter(log, &diagnostic)
				if err := cmd.Start(); err != nil {
					return err
				}
				// The profile's launcher becomes the frontend, so stopping
				// the one process stops the reload.
				stop := context.AfterFunc(ctx, func() { cmd.Process.Kill() })
				err := cmd.Wait()
				stop()
				var exit *exec.ExitError
				if ctx.Err() == nil && errors.As(err, &exit) && exit.ExitCode() == 1 && diagnostic.Len() > 0 {
					rejected = fmt.Errorf("%w: %s", task.ErrInterfaceRejected, strings.TrimSpace(diagnostic.String()))
					return nil
				}
				return err
			}}
			if err := env.Execute(ctx, []task.Action{action}); err != nil {
				return nil, err
			}
			if rejected != nil {
				return nil, rejected
			}
			output := filepath.Join(root, "module.tar")
			return map[string]string{"module": output}, archive.Write(out, output)
		},
	}
}
