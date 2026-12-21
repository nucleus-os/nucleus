package android

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

type androidBuild struct {
	roots                                                         []string
	product                                                       string
	scratch, staged, products, directory, sdk, compiler, bindings string
	// command returns a command in the root the host was built in.
	command func(path, directory string, args ...string) process.Command
}

func (b androidBuild) intermediate(name, suffix string) string {
	return filepath.Join(b.scratch, "out", "Intermediates.noindex", b.product+".build", "Release-android-aarch64", name+"-t.build", "Objects-normal", "aarch64", name+suffix)
}

// Swift Build produces one file list per target, including generated
// JNI thunks. Read the destination lists only.
// The generated manifest in the host key already records each direct edge.
func checkImports(ctx context.Context, env *task.Env, g framework.Graph, b androidBuild) (string, error) {
	var actions []task.Action
	expected := map[string][]string{}
	for _, name := range g.Closure(b.roots, framework.Android) {
		m := g.Module(name)
		if m.Kind != framework.Library || m.Package != "" {
			continue
		}
		list := b.intermediate(name, ".SwiftFileList")
		if info, err := os.Stat(list); err != nil || info.Size() == 0 {
			return "", fmt.Errorf("%s: missing Android compiler source list %s", name, list)
		}
		args := []string{"-emit-imported-modules", "-module-name", name, "-target", triple, "-swift-version", "6", "-O", "-DSWIFT_PACKAGE",
			"-sdk", filepath.Join(b.sdk, "ndk-sysroot"), "-resource-dir", filepath.Join(b.sdk, "swift-resources", "usr", "lib", "swift-aarch64")}
		for _, f := range m.Upcoming {
			args = append(args, "-enable-upcoming-feature", f)
		}
		for _, f := range m.Experimental {
			args = append(args, "-enable-experimental-feature", f)
		}
		for _, setting := range m.SwiftDefines {
			if len(setting.Platforms) == 0 || slices.Contains(setting.Platforms, framework.Android) {
				for _, v := range setting.Values {
					args = append(args, "-D"+v)
				}
			}
		}
		if m.Cxx {
			args = append(args, "-cxx-interoperability-mode=default", "-Xcc", "-std=c++20")
		}
		// SwiftPM retains other products between builds. Expose only the
		// closure of this target to canImport.
		search := filepath.Join(b.directory, name)
		if err := os.Mkdir(search, 0755); err != nil {
			return "", err
		}
		args = append(args, "-I", search)
		for _, dep := range g.Closure([]string{name}, framework.Android) {
			if dep == name {
				continue
			}
			switch g.Module(dep).Kind {
			case framework.Library:
				if dep == "SwiftJava" {
					args = append(args, "-I", filepath.Join(b.bindings, "modules"), "-I", filepath.Join(b.bindings, "modules", "CSwiftJavaJNI"))
					continue
				}
				file := dep + ".swiftmodule"
				if err := os.Symlink(filepath.Join(b.products, file), filepath.Join(search, file)); err != nil {
					return "", err
				}
			case framework.CLibrary, framework.SystemLibrary:
				generated := filepath.Join(b.scratch, "out", "Intermediates.noindex", "GeneratedModuleMaps-android-aarch64", dep+".modulemap")
				if _, err := os.Stat(generated); err == nil {
					args = append(args, "-Xcc", "-fmodule-map-file="+generated)
				} else {
					args = append(args, "-I", filepath.Join(b.staged, "Sources", dep), "-I", filepath.Join(b.staged, "Sources", dep, "include"))
				}
			}
		}
		args = append(args, "@"+list, "-o", filepath.Join(search, "imports"))
		actions = append(actions, task.Action{Name: "android.imports." + name, Command: b.command(b.compiler, b.staged, args...)})
		expected[name] = nil
		for _, edge := range m.Imports {
			if edge.Use == "" && (len(edge.Platforms) == 0 || slices.Contains(edge.Platforms, framework.Android)) {
				expected[name] = append(expected[name], edge.Name)
			}
		}
	}
	if len(actions) == 0 {
		return "", fmt.Errorf("Android host has no Swift compiler inputs")
	}
	if err := env.Execute(ctx, actions); err != nil {
		return "", err
	}
	observations := map[string][]string{}
	for _, action := range actions {
		name := strings.TrimPrefix(action.Name, "android.imports.")
		data, err := os.ReadFile(filepath.Join(b.directory, name, "imports"))
		if err != nil {
			return "", err
		}
		var observed []string
		for _, dep := range strings.Fields(string(data)) {
			if dep != name && g.Declared(dep) {
				observed = append(observed, dep)
			}
		}
		slices.Sort(observed)
		observed = slices.Compact(observed)
		slices.Sort(expected[name])
		if !slices.Equal(observed, expected[name]) {
			return "", fmt.Errorf("%s on %s: compiler imports %v, declared %v", name, triple, observed, expected[name])
		}
		observations[name] = observed
	}
	data, err := json.Marshal(observations)
	if err != nil {
		return "", err
	}
	output := filepath.Join(b.directory, "imports.json")
	return output, os.WriteFile(output, data, 0644)
}
