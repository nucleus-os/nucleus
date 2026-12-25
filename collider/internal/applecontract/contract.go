// Package applecontract gives macOS release compiles a compiler-independent
// dependency key while retaining the original interfaces for Swift and tooling.
package applecontract

import (
	"archive/tar"
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Attach changes only first-party Swift framework compiles in this build.
// Tests and programs continue to consume the actual host binary modules.
func Attach(tasks []task.Task, build framework.Build) {
	swift := map[string]bool{}
	for _, m := range build.Graph.Modules {
		if m.Kind == framework.Library && m.Package == "" {
			swift[build.CompileTask(m.Name)] = true
		}
	}
	for i := range tasks {
		t := &tasks[i]
		if !swift[t.Name] {
			continue
		}
		inputs, run := t.Inputs, t.Run
		t.Recipe = identity.Module + "/internal/applecontract"
		t.Outputs = append(t.Outputs, "contract")
		t.Early = append(t.Early, "contract")
		for producer, slots := range t.Reads {
			if at := slices.Index(slots, "interface"); at >= 0 && swift[producer] {
				slots[at] = "contract"
			}
		}
		t.Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			view := *env
			view.Digest = func(producer, slot string) (string, error) {
				if slot == "interface" && swift[producer] {
					slot = "contract"
				}
				return env.Digest(producer, slot)
			}
			return inputs(ctx, &view)
		}
		t.Run = func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			path := filepath.Join(directory, "contract")
			written := false
			view := *env
			view.Offer = func(outputs map[string]string) error {
				if err := fingerprint(outputs["interface"], path); err != nil {
					return err
				}
				written = true
				outputs["contract"] = path
				return env.Offer(outputs)
			}
			outputs, err := run(ctx, &view, directory)
			if err != nil {
				return nil, err
			}
			if !written {
				// Once handed on, a consumer may be reading it.
				if err := fingerprint(outputs["interface"], path); err != nil {
					return nil, err
				}
			}
			outputs["contract"] = path
			return outputs, nil
		}
	}
}

var compilerPatch = regexp.MustCompile(`( -interface-compiler-version [0-9]+\.[0-9]+)\.[0-9]+( |$)`)

// Keep language, target, compiler major/minor, feature flags and every
// serialized body. Do not rewrite lines in the body of an interface.
func normalized(data []byte) []byte {
	lines := bytes.SplitN(data, []byte("\n"), 5)
	if len(lines) == 5 && bytes.HasPrefix(lines[1], []byte("// swift-compiler-version: Apple Swift version ")) &&
		bytes.HasPrefix(lines[3], []byte("// swift-module-flags-ignorable: ")) && bytes.Contains(lines[3], []byte(" -interface-compiler-version ")) {
		lines[1] = nil
		lines[3] = compilerPatch.ReplaceAll(lines[3], []byte("$1$2"))
	}
	return bytes.Join(lines, []byte("\n"))
}

func fingerprint(path, output string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	reader := tar.NewReader(file)
	var manifest bytes.Buffer
	for {
		header, err := reader.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		data, err := io.ReadAll(reader)
		if err != nil {
			return err
		}
		if strings.HasSuffix(header.Name, ".swiftinterface") {
			data = normalized(data)
		}
		fmt.Fprintf(&manifest, "%q %x\n", header.Name, sha256.Sum256(data))
	}
	if manifest.Len() == 0 {
		return fmt.Errorf("empty interface archive %s", path)
	}
	return os.WriteFile(output, manifest.Bytes(), 0644)
}
