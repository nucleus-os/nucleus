// Package swiftjava builds Linux tools used to generate JNI bindings.
// Its tools link the host C and C++ runtimes even with static Swift.
package swiftjava

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/javapackage"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpmstage"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const pins = "platforms/android/Package.resolved"

func Generator(name string) task.Task {
	return task.Task{
		Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/swiftjava",
		Tools: []string{"swift", "libc6-dev", "libstdc++-15-dev"}, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			files, err := identity.GitSources(ctx, env.Workspace, append([]string{pins}, javapackage.LocalPackages...))
			return identity.Inputs{Sources: files}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := javapackage.CheckLocalPackages(ctx, env.Workspace); err != nil {
				return nil, err
			}
			linux, err := role.FindLinuxToolchain(ctx)
			if err != nil {
				return nil, err
			}
			products, err := build(ctx, env, name, directory, linux.Swift(), linux.Usr())
			if err != nil {
				return nil, err
			}
			stage := filepath.Join(directory, "tools")
			if err := os.Mkdir(stage, 0755); err != nil {
				return nil, err
			}
			// GCC startup objects record the host's patch release in .comment.
			var strip []task.Action
			for _, tool := range []string{"swift-java", "SwiftJavaMacros"} {
				strip = append(strip, task.Action{Name: name + ".strip." + tool, Command: process.Command{
					Path: filepath.Join(linux.Bin, "llvm-objcopy"), Dir: products, Isolated: true,
					Args: []string{"--remove-section=.comment", tool, filepath.Join(stage, tool)},
				}})
			}
			if err := env.Execute(ctx, strip); err != nil {
				return nil, err
			}
			const bundle = "swift-binding-generator-core_SwiftExtract.bundle"
			if err := os.CopyFS(filepath.Join(stage, bundle), os.DirFS(filepath.Join(products, bundle))); err != nil {
				return nil, err
			}
			if err := normalizeConfig(filepath.Join(stage, bundle, "static-build-config.json")); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(stage, output)
		},
	}
}

// The compiler emits the SwiftIfConfig StaticBuildConfiguration sets
// in hash iteration order. Preserve ordered fields such as version
// components and targetAtomicBitWidths exactly as the compiler wrote them.
func normalizeConfig(path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var config map[string]json.RawMessage
	if err := json.Unmarshal(data, &config); err != nil {
		return err
	}
	for _, key := range []string{"attributes", "features", "customConditions", "targetOSs", "targetArchitectures", "targetEnvironments", "targetRuntimes", "targetPointerAuthenticationSchemes", "targetObjectFileFormats"} {
		var items []string
		if err := json.Unmarshal(config[key], &items); err != nil {
			return err
		}
		slices.Sort(items)
		config[key], err = json.Marshal(items)
		if err != nil {
			return err
		}
	}
	data, err = json.Marshal(config)
	if err != nil {
		return err
	}
	return os.WriteFile(path, data, 0644)
}

func build(ctx context.Context, env *task.Env, name, directory, swift, usr string) (string, error) {
	variables := []string{"HOME=" + os.Getenv("HOME"), "PATH=" + filepath.Dir(swift) + ":/usr/bin:/bin"}
	const workspacePath = ".nucleus/swiftpm/swift-java-tools"
	base := filepath.Join(env.Workspace, workspacePath)
	staged := filepath.Join(base, "swift-java")
	scratch := filepath.Join(base, "build")
	next := filepath.Join(directory, "package")
	if err := os.Mkdir(next, 0755); err != nil {
		return "", err
	}
	if err := swiftpmstage.CopyFile(filepath.Join(env.Workspace, javapackage.Source, "Package.swift"), filepath.Join(next, "Package.swift"), 0644); err != nil {
		return "", err
	}
	if err := swiftpmstage.CopyFile(filepath.Join(env.Workspace, pins), filepath.Join(next, "Package.resolved"), 0644); err != nil {
		return "", err
	}
	pkg, err := filepath.Rel(filepath.Join(workspacePath, "swift-java"), javapackage.Source)
	if err != nil {
		return "", err
	}
	for _, dir := range []string{"Sources", "Plugins"} {
		if err := os.Symlink(filepath.Join(pkg, dir), filepath.Join(next, dir)); err != nil {
			return "", err
		}
	}
	if err := os.MkdirAll(base, 0755); err != nil {
		return "", err
	}
	if err := swiftpmstage.Install(next, staged); err != nil {
		return "", err
	}
	core, err := filepath.Rel(workspacePath, javapackage.Core)
	if err != nil {
		return "", err
	}
	link := filepath.Join(base, "swift-java-jni-core")
	if err := os.Remove(link); err != nil && !os.IsNotExist(err) {
		return "", err
	}
	if err := os.Symlink(core, link); err != nil {
		return "", err
	}

	common := []string{"--package-path", staged, "--scratch-path", scratch}
	// Swift embeds #filePath literals even with debug paths remapped.
	// Build from the same private path on each runner. Relative source links
	// keep SwiftPM resolution on the host and compilation offline.
	const root = "/mnt/nucleus"
	build := []string{"build", "--package-path", filepath.Join(root, workspacePath, "swift-java"), "--scratch-path", filepath.Join(root, workspacePath, "build")}
	build = append(build, "--disable-automatic-resolution", "-c", "release")
	// These executables run only during the build. Avoid optimizing SwiftSyntax
	// and keep the checkout and toolchain paths out of the transported tools.
	// Select BFD explicitly because Swift otherwise uses gold when installed.
	build = append(build, "--static-swift-stdlib", "-debug-info-format", "none", "-Xlinker", "-s", "-Xlinker", "--build-id=none", "-Xswiftc", "-Onone", "-Xswiftc", "-disable-cmo",
		"-Xswiftc", "-use-ld=bfd",
		"-Xswiftc", "-Xfrontend", "-Xswiftc", "-disable-incremental-llvm-codegen")
	for _, mapping := range []string{env.Workspace + "=.", usr + "=/swift/usr"} {
		build = append(build, "-Xswiftc", "-file-prefix-map", "-Xswiftc", mapping, "-Xcc", "-ffile-prefix-map="+mapping)
	}

	cmd := func(args []string, offline bool) process.Command {
		c := process.Command{Path: swift, Dir: staged, Env: variables, Args: args, Isolated: offline}
		if offline {
			c.Mounts = []process.Mount{{Target: "/mnt"}, {Source: env.Workspace, Target: root}}
		}
		return c
	}
	resolve := append(append([]string{"package"}, common...), "--only-use-versions-from-resolved-file", "resolve")
	generator := append(build, "--product", "swift-java")
	if err := env.Execute(ctx, []task.Action{
		{Name: name + ".resolve", Command: cmd(resolve, false)},
		{Name: name + ".compile", After: []string{name + ".resolve"}, Class: task.Compile, Exclusive: true, Command: cmd(generator, true)},
	}); err != nil {
		return "", err
	}

	return filepath.Join(scratch, "out", "Products", "Release-linux-x86_64"), nil
}
