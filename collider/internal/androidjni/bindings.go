package androidjni

import (
	"context"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/javapackage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const (
	Module    = "AndroidJNI"
	Triple    = "aarch64-unknown-linux-android" + skia.AndroidAPI
	swiftJava = javapackage.Source
	jniCore   = javapackage.Core
)

// Bindings keeps the Linux generator and its SwiftSyntax dependencies out of
// the application's build. Only destination modules, generated sources and
// the Android runtime cross the product boundary.
func Bindings(source, name, generator, runtime string) task.Task {
	return Environment.Reads(task.Task{
		Name: name, Needs: []string{generator, runtime}, Role: role.Linux, Recipe: recipe,
		Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sdk, err := ReadSwiftSDK(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			tools, err := env.Digest(generator, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			compiled, err := env.Digest(runtime, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, append([]string{source}, javapackage.LocalPackages...))
			return identity.Inputs{Consumed: map[string]string{"generator": tools, "runtime": compiled}, Sources: sources, Arguments: []string{Triple, sdk.Archive.SHA256, Module}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := javapackage.CheckLocalPackages(ctx, env.Workspace); err != nil {
				return nil, err
			}
			chain, err := OpenToolchain(ctx, env, directory)
			if err != nil {
				return nil, err
			}
			defer chain.Installed.Release()
			products, err := env.Tree(ctx, generator)
			if err != nil {
				return nil, err
			}
			stage := filepath.Join(directory, "stage")
			for _, assembly := range []string{"Application", "Qualification"} {
				if err := chain.extract(ctx, env, name, source, directory, products, stage, assembly); err != nil {
					return nil, err
				}
			}
			compiled, err := env.Tree(ctx, runtime)
			if err != nil {
				return nil, err
			}
			if err := swiftpmstage.CopyTree(filepath.Join(compiled, "modules"), filepath.Join(stage, "modules")); err != nil {
				return nil, err
			}
			if err := swiftpmstage.CopyFile(filepath.Join(compiled, library), filepath.Join(stage, library), 0755); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(stage, output)
		},
	})
}

func (chain toolchain) extract(ctx context.Context, env *task.Env, name, source, directory, products, stage, assembly string) error {
	input := filepath.Join(directory, assembly)
	if assembly == "Application" {
		stage = filepath.Join(stage, "application")
	}
	files, err := identity.GitSources(ctx, env.Workspace, []string{source})
	if err != nil {
		return err
	}
	for _, file := range files {
		// Raw JNI entry points already have C linkage. Extract only the Swift facades.
		if filepath.Base(file.Path) == "AndroidJNI.swift" || filepath.Base(file.Path) == "Smoke.swift" || filepath.Base(file.Path) == "Load.swift" {
			continue
		}
		relative, err := filepath.Rel(source, file.Path)
		if err != nil {
			return err
		}
		if !Included(relative, assembly == "Application") {
			continue
		}
		if err := swiftpmstage.CopyFile(filepath.Join(env.Workspace, file.Path), filepath.Join(input, relative), 0644); err != nil {
			return err
		}
	}
	args := []string{"jextract", "--config", filepath.Join(input, "swift-java.config"), "--swift-module", Module,
		"--input-swift", input, "--output-java", filepath.Join(stage, "java"), "--output-swift", filepath.Join(stage, "swift"), "--write-empty-files"}
	for _, module := range []string{"SwiftJava", "SwiftJavaRuntimeSupport"} {
		path := filepath.Join(env.Workspace, swiftJava, "Sources", module)
		args = append(args, "--depends-on", module+"="+filepath.Join(path, "swift-java.config")+","+path)
	}
	return env.Execute(ctx, []task.Action{{
		Name: name + ".extract." + assembly, Command: chain.Command(filepath.Join(products, "swift-java"), env.Workspace, args...),
	}})
}

// Included selects the same assembly sources for jextract and SwiftPM.
func Included(relative string, application bool) bool {
	dir := filepath.Base(filepath.Dir(relative))
	if application {
		return dir != "Qualification"
	}
	return dir != "Application"
}
