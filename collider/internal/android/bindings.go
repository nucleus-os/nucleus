package android

import (
	"context"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const (
	jniModule = "NucleusAndroidJNI"
	swiftJava = "third-party/swift-java"
	jniCore   = "third-party/swift-java-jni-core"
)

// Bindings keeps the Linux generator and its SwiftSyntax dependencies out of
// the application's build. Only destination modules, generated sources and
// the Android runtime cross the product boundary.
func Bindings(graph framework.Graph, name string) task.Task {
	source := graph.Module(jniModule).Path
	return task.Task{
		Name: name, Role: role.Linux, Recipe: recipe,
		Outputs: []string{"tree"}, Tools: []string{"swift", role.AndroidNDKTool},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sdk, err := readSwiftSDK(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, append([]string{pins, source}, LocalPackages...))
			return identity.Inputs{Sources: sources, Arguments: []string{triple, sdk.Archive.SHA256, jniModule}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := checkLocalPackages(ctx, env.Workspace); err != nil {
				return nil, err
			}
			chain, err := openToolchain(ctx, env)
			if err != nil {
				return nil, err
			}
			defer chain.installed.Release()
			products, err := chain.buildGenerator(ctx, env, name, directory)
			if err != nil {
				return nil, err
			}
			stage := filepath.Join(directory, "stage")
			if err := chain.extract(ctx, env, name, source, directory, products, stage); err != nil {
				return nil, err
			}
			if err := copyTree(filepath.Join(env.Workspace, jniCore, "Sources", "CSwiftJavaJNI", "include"), filepath.Join(stage, "modules", "CSwiftJavaJNI")); err != nil {
				return nil, err
			}
			if err := chain.buildRuntime(ctx, env, name, directory, stage, filepath.Join(products, "SwiftJavaMacros")); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(stage, output)
		},
	}
}

func (chain toolchain) buildGenerator(ctx context.Context, env *task.Env, name, directory string) (string, error) {
	swift, variables := chain.swift, chain.variables

	base := filepath.Join(env.Workspace, ".nucleus", "swiftpm", "android-bindings")
	staged := filepath.Join(base, "swift-java")
	scratch := filepath.Join(base, "build")
	next := filepath.Join(directory, "package")
	if err := copyFile(filepath.Join(env.Workspace, swiftJava, "Package.swift"), filepath.Join(next, "Package.swift")); err != nil {
		return "", err
	}
	if err := copyFile(filepath.Join(env.Workspace, pins), filepath.Join(next, "Package.resolved")); err != nil {
		return "", err
	}
	for _, dir := range []string{"Sources", "Plugins"} {
		if err := os.Symlink(filepath.Join(env.Workspace, swiftJava, dir), filepath.Join(next, dir)); err != nil {
			return "", err
		}
	}
	if err := os.MkdirAll(base, 0755); err != nil {
		return "", err
	}
	if err := installPackage(next, staged); err != nil {
		return "", err
	}
	core := filepath.Join(env.Workspace, jniCore)
	link := filepath.Join(base, "swift-java-jni-core")
	if err := os.Remove(link); err != nil && !os.IsNotExist(err) {
		return "", err
	}
	if err := os.Symlink(core, link); err != nil {
		return "", err
	}

	common := []string{"--package-path", staged, "--scratch-path", scratch}
	build := append([]string{"build"}, common...)
	build = append(build, "--disable-automatic-resolution", "-c", "release")
	build = append(build, chain.flags...)

	cmd := func(args []string, offline bool) process.Command {
		return process.Command{Path: swift, Dir: staged, Env: variables, Args: args, Isolated: offline}
	}
	resolve := append(append([]string{"package"}, common...), "--only-use-versions-from-resolved-file", "resolve")
	generator := append(build, "--product", "swift-java")
	if err := env.Execute(ctx, []task.Action{
		{Name: name + ".resolve", Command: cmd(resolve, false)},
		{Name: name + ".generator", After: []string{name + ".resolve"}, Exclusive: true, Command: cmd(generator, true)},
	}); err != nil {
		return "", err
	}

	return filepath.Join(scratch, "out", "Products", "Release-linux-x86_64"), nil
}

func (chain toolchain) extract(ctx context.Context, env *task.Env, name, source, directory, products, stage string) error {
	input := filepath.Join(directory, "jni")
	files, err := identity.GitSources(ctx, env.Workspace, []string{source})
	if err != nil {
		return err
	}
	for _, file := range files {
		relative, err := filepath.Rel(source, file.Path)
		if err != nil {
			return err
		}
		if err := copyFile(filepath.Join(env.Workspace, file.Path), filepath.Join(input, relative)); err != nil {
			return err
		}
	}
	args := []string{"jextract", "--config", filepath.Join(input, "swift-java.config"), "--swift-module", jniModule,
		"--input-swift", input, "--output-java", filepath.Join(stage, "java"), "--output-swift", filepath.Join(stage, "swift"), "--write-empty-files"}
	for _, module := range []string{"SwiftJava", "SwiftJavaRuntimeSupport"} {
		path := filepath.Join(env.Workspace, swiftJava, "Sources", module)
		args = append(args, "--depends-on", module+"="+filepath.Join(path, "swift-java.config")+","+path)
	}
	return env.Execute(ctx, []task.Action{{
		Name: name + ".extract", Command: process.Command{
			Path: filepath.Join(products, "swift-java"), Dir: env.Workspace, Env: chain.variables, Args: args, Isolated: true,
		},
	}})
}
