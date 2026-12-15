package android

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/javapackage"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// project is the Gradle build that packages the Android host.
const project = "platforms/android/gradle"

// Project runs the Gradle project's verifyDebug, which tests the Kotlin
// wrapper, assembles the library AAR and the signed smoke application, and
// checks what each carries. Its output is the verified AAR.
//
// Gradle resolves the Android Gradle plugin from Maven and its own
// distribution from the wrapper's pin, so the run reaches the network. It
// runs on the Java the project pins, from JAVA_HOME, and the Android SDK at
// ANDROID_HOME; the project's version catalog pins both and the build checks
// them.
func Project(name, host string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.Linux,
		Needs:   []string{host},
		Recipe:  recipe,
		Outputs: []string{"aar"},
		Tools:   []string{role.AndroidNDKTool},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			// Gradle compiles SwiftKitCore Java sources directly from the checkout.
			sources, err := identity.GitSources(ctx, env.Workspace, []string{project, javapackage.Source})
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(host, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{Sources: sources, Consumed: map[string]string{"host": digest}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			ndk, _, err := env.Baseline.AndroidNDK()
			if err != nil {
				return nil, err
			}
			tree, err := env.Tree(ctx, host)
			if err != nil {
				return nil, err
			}
			variables := []string{"PATH=/usr/bin:/bin", "HOME=" + os.Getenv("HOME")}
			for _, name := range []string{"JAVA_HOME", "ANDROID_HOME", "GRADLE_USER_HOME"} {
				if value, ok := os.LookupEnv(name); ok {
					variables = append(variables, name+"="+value)
				}
			}
			build := filepath.Join(directory, "gradle")
			libraries := filepath.Join(tree, "lib", "arm64-v8a")
			root := filepath.Join(env.Workspace, project)
			if err := env.Execute(ctx, []task.Action{{
				Name: name + ".verify",
				Command: process.Command{
					Path: filepath.Join(root, "gradlew"), Dir: root, Env: variables,
					Args: []string{
						"verifyDebug", "--no-daemon",
						// Gradle keeps its project cache beside its outputs, not
						// in the checkout.
						"--project-cache-dir", filepath.Join(build, "project-cache"),
						"-Pnucleus.buildRoot=" + filepath.Join(build, "projects"),
						"-Pnucleus.androidNdk=" + ndk,
						"-Pnucleus.nativeLibrary=" + filepath.Join(libraries, "lib"+product+".so"),
						"-Pnucleus.swiftJavaLibrary=" + filepath.Join(libraries, "libSwiftJava.so"),
						"-Pnucleus.cxxRuntime=" + filepath.Join(libraries, "libc++_shared.so"),
						"-Pnucleus.generatedJava=" + filepath.Join(tree, "java"),
					},
				},
			}}); err != nil {
				return nil, err
			}
			aar := filepath.Join(build, "projects", "nucleus", "outputs", "aar", "nucleus-debug.aar")
			if _, err := os.Stat(aar); err != nil {
				return nil, fmt.Errorf("verifyDebug left no AAR: %w", err)
			}
			return map[string]string{"aar": aar}, nil
		},
	}
}
