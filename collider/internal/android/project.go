package android

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/javapackage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/maven"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// project is the Gradle build that packages the Android host.
const project = "platforms/android/gradle"

// Repositories resolves all dependencies from the pinned offline Gradle repository.
var Repositories = maven.Init(linuxroot.MavenRoot)

// Project runs the Gradle project's verifyDebug, which tests the Kotlin
// wrapper, assembles the library AAR and the signed smoke application, and
// checks what each carries. Its output is the verified AAR.
//
// Gradle runs offline in a root that holds the pinned Gradle, the JDK, the
// Android SDK and NDK, and a Maven repository of the artifacts the
// project's verification metadata pins. The project's version catalog names
// the same versions and the build checks them. It reads the checkout and
// writes only the task's own directory.
func Project(name, host string) task.Task {
	return gradleProject(name, host, false)
}

// AAR builds the reusable release wrapper directly from the application bindings.
func AAR() task.Task {
	return gradleProject("android.aar", "android.bindings", true)
}

func licenses(root string) map[string]string {
	return map[string]string{"Bitmeadow": filepath.Join(root, "LICENSE"), "SwiftJava": filepath.Join(root, javapackage.Source, "LICENSE.txt"), "SwiftJavaJNICore": filepath.Join(root, javapackage.Core, "LICENSE.txt")}
}

func gradleProject(name, host string, release bool) task.Task {
	paths := []string{project}
	if release {
		// Configure the root project but never stage debug code, tests or smoke assets.
		paths = []string{project + "/build.gradle.kts", project + "/settings.gradle.kts",
			project + "/gradle.properties", project + "/gradle/libs.versions.toml",
			project + "/gradle/verification-metadata.xml", project + "/smoke-app/build.gradle.kts",
			project + "/bitmeadow/build.gradle.kts", project + "/bitmeadow/src/main"}
	}
	inputs := append(paths, javapackage.Source)

	return linuxroot.AndroidPackage.Reads(task.Task{
		Name:    name,
		Role:    role.Linux,
		Needs:   []string{host},
		Recipe:  recipe,
		Outputs: []string{"aar"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			// Gradle compiles SwiftKitCore Java sources directly from the checkout.
			sources, err := identity.GitSources(ctx, env.Workspace, inputs)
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
			tree, err := env.Tree(ctx, host)
			if err != nil {
				return nil, err
			}
			root, err := linuxroot.AndroidPackage.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			extracted, err := filepath.Rel(env.Workspace, tree)
			if err != nil || !filepath.IsLocal(extracted) {
				return nil, fmt.Errorf("the host's tree %s is outside the checkout", tree)
			}
			// Gradle writes beside each project it configures, so it builds
			// a copy of the project's keyed sources in the task's directory:
			// the checkout stays read-only, whoever owns it, and nothing a
			// host's own Gradle left in the project reaches the build.
			sources, err := identity.GitSources(ctx, env.Workspace, paths)
			if err != nil {
				return nil, err
			}
			staged := filepath.Join(directory, "project")
			for _, file := range sources {
				relative, err := filepath.Rel(project, file.Path)
				if err != nil {
					return nil, err
				}
				mode := os.FileMode(0644)
				if file.Mode == "100755" {
					mode = 0755
				}
				if err := swiftpmstage.CopyFile(filepath.Join(env.Workspace, file.Path), filepath.Join(staged, relative), mode); err != nil {
					return nil, err
				}
			}
			// The checkout, the project and the task's directory mount at
			// paths of the root's own, so no path Gradle records names
			// where a checkout is.
			const work = "/mnt/work"
			source := filepath.Join(linuxroot.Checkout, project)
			goal := "verifyDebug"
			root = root.With(
				process.Bind{Source: env.Workspace, Target: linuxroot.Checkout},
				process.Bind{Source: staged, Target: source, Writable: true},
				process.Bind{Source: directory, Target: work, Writable: true},
			)
			tree = filepath.Join(linuxroot.Checkout, extracted)
			if release {
				goal = ":bitmeadow:verifyReleaseAar"
				tree = filepath.Join(tree, "application")
			}
			build := filepath.Join(work, "gradle")
			home := filepath.Join(work, "home")
			script := filepath.Join(work, "repositories.init.gradle")
			if err := os.WriteFile(filepath.Join(directory, filepath.Base(script)), []byte(Repositories), 0644); err != nil {
				return nil, err
			}
			libraries := filepath.Join(tree, "lib")
			if err := env.Execute(ctx, []task.Action{{
				Name: name + ".verify",
				Command: process.Command{
					Path: linuxroot.GradleRoot + "/bin/gradle", Dir: source, Isolated: true, Root: root,
					Env: []string{
						"PATH=" + linuxroot.JavaHome + "/bin:/usr/bin", "HOME=" + process.Home,
						"JAVA_HOME=" + linuxroot.JavaHome, "ANDROID_HOME=" + linuxroot.AndroidSDKRoot,
						// Gradle's own state, the Android plugin's and
						// Kotlin's go to the task's directory with the
						// outputs, never to the checkout or the account.
						"GRADLE_USER_HOME=" + filepath.Join(home, "gradle"), "ANDROID_USER_HOME=" + filepath.Join(home, "android"),
					},
					Args: []string{
						// The project asks for Gradle's task cache, which
						// would only fill a home that ends with the action.
						goal, "--no-daemon", "--offline", "--no-build-cache", "--init-script", script,
						"--project-cache-dir", filepath.Join(build, "project-cache"),
						"-Pkotlin.project.persistent.dir=" + filepath.Join(build, "kotlin"),
						"-Pbitmeadow.buildRoot=" + filepath.Join(build, "projects"),
						"-Pbitmeadow.androidNdk=" + linuxroot.NDKRoot,
						"-Pbitmeadow.nativeLibraries=" + libraries,
						"-Pbitmeadow.runtimeAssets=" + filepath.Join(tree, "assets"),
						"-Pbitmeadow.generatedJava=" + filepath.Join(tree, "java"),
					},
				},
			}}); err != nil {
				return nil, err
			}
			variant := "debug"
			if release {
				variant = "release"
			}
			aar := filepath.Join(directory, "gradle", "projects", "bitmeadow", "outputs", "aar", "bitmeadow-"+variant+".aar")
			if _, err := os.Stat(aar); err != nil {
				return nil, fmt.Errorf("%s left no AAR: %w", goal, err)
			}
			apk := filepath.Join(directory, "gradle/projects/smoke-app/outputs/apk/debug/smoke-app-debug.apk")
			if release {
				return map[string]string{"aar": aar}, nil
			}
			if err := androidapp.CheckPackage(apk); err != nil {
				return nil, err
			}
			return map[string]string{"aar": aar}, nil
		},
	})
}
