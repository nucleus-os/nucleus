// Package androidstandalone qualifies the public executable outside the checkout.
package androidstandalone

import (
	"archive/zip"
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/android"
	"github.com/nucleus-os/nucleus/collider/internal/androidjni"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdkfixture"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpmstage"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const fixture = "collider/internal/android/testdata/standalone"

// APK returns a private, signed fixture build within the current verification.
func APK(dir string, revision int) string {
	return filepath.Join(dir, fmt.Sprintf("Beacon-%d.apk", revision))
}

func checkBeacon(path, want string) error {
	apk, err := zip.OpenReader(path)
	if err != nil {
		return err
	}
	defer apk.Close()
	// Beacon imports only Nucleus. SwiftJava uses FoundationEssentials,
	// but a plain window should never require the full Foundation runtime.
	for _, entry := range apk.File {
		switch filepath.Base(entry.Name) {
		case "libFoundation.so", "libFoundationInternationalization.so", "lib_FoundationICU.so":
			return fmt.Errorf("unexpected Foundation dependency in Beacon: %s", entry.Name)
		}
	}
	asset, err := apk.Open("assets/beacon.txt")
	if err != nil {
		return err
	}
	defer asset.Close()
	data, err := io.ReadAll(asset)
	if err != nil {
		return err
	}
	if strings.TrimSpace(string(data)) != want {
		return fmt.Errorf("application asset %q, expected %q", data, want)
	}
	return nil
}

// Test runs the installed CLI in a networkless root with only the fixture,
// preselected Android SDK and tools. No Collider or workspace is mounted.
func Test(name string, edits int) task.Task {
	sandbox := linuxroot.Environment{
		Layers: []string{linuxroot.Runtime, linuxroot.Compiler, linuxroot.Tools, linuxroot.Java},
		Mounts: append([]linuxroot.Mount{{Tree: linuxroot.Swift, Target: linuxroot.SwiftRoot}}, linuxroot.AndroidPackage.Mounts...),
	}
	return sandbox.Reads(task.Task{Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/androidstandalone", Needs: []string{"android.bundle"}, Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			files, err := identity.GitSources(ctx, env.Workspace, []string{fixture, role.ToolchainInputs})
			if err != nil {
				return identity.Inputs{}, err
			}
			command, err := identity.RecipeSources(ctx, env.Workspace, identity.Module+"/cmd/nucleus")
			if err != nil {
				return identity.Inputs{}, err
			}
			files = append(files, command...)
			tree, err := env.Digest("android.bundle", "tree")
			return identity.Inputs{Sources: files, Consumed: map[string]string{"bundle": tree}}, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			tree, err := env.Tree(ctx, "android.bundle")
			if err != nil {
				return nil, err
			}
			root, err := sandbox.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			chain, err := androidjni.OpenToolchain(ctx, env)
			if err != nil {
				return nil, err
			}
			defer chain.Installed.Release()
			work := filepath.Join(dir, "project")
			if err := swiftpmstage.CopyTree(filepath.Join(env.Workspace, fixture), work); err != nil {
				return nil, err
			}
			if err := sdkfixture.Lock(work, sdkfixture.Version, sdkfixture.Revision); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(dir, "repositories.init.gradle"), []byte(android.Repositories), 0644); err != nil {
				return nil, err
			}
			// Keep HOME across isolated builds so the CLI's default debug
			// signing key must survive both updates without path overrides.
			if err := os.MkdirAll(filepath.Join(work, ".build/user"), 0700); err != nil {
				return nil, err
			}
			cli := filepath.Join(dir, "nucleus")
			goTool := filepath.Join(runtime.GOROOT(), "bin", "go")
			build := exec.CommandContext(ctx, goTool, "build", "-trimpath", "-buildvcs=false", "-mod=readonly", "-o", cli, "./cmd/nucleus")
			build.Dir = filepath.Join(env.Workspace, "collider")
			build.Env = append(os.Environ(), "CGO_ENABLED=0", "GOWORK=off", "GOPROXY=off")
			if out, err := build.CombinedOutput(); err != nil {
				return nil, fmt.Errorf("compile nucleus: %w: %s", err, out)
			}
			const source = "/mnt/application"
			const sdks = "/opt/nucleus"
			bundle := filepath.Base(filepath.Dir(chain.SDKRoot))
			swiftHome := filepath.Join(dir, "swift-sdks")
			if err := os.MkdirAll(filepath.Join(swiftHome, bundle), 0755); err != nil {
				return nil, err
			}
			root = root.With(
				process.Bind{Source: swiftHome, Target: androidjni.SDKs, Writable: true},
				process.Bind{Source: filepath.Join(chain.Installed.Path, bundle), Target: filepath.Join(androidjni.SDKs, bundle)},
				process.Bind{Source: tree, Target: sdks},
				process.Bind{Source: filepath.Join(dir, "repositories.init.gradle"), Target: "/mnt/repositories.init.gradle"},
				process.Bind{Source: cli, Target: "/opt/bin/nucleus"},
				process.Bind{Source: work, Target: source, Writable: true})
			cmd := process.Command{
				Path: "/opt/bin/nucleus", Args: []string{"build", "--platform", "android", "--json"},
				Dir: source, Root: root, Isolated: true,
				Env: []string{
					"PATH=" + linuxroot.SwiftBin + ":" + linuxroot.JavaHome + "/bin:" + linuxroot.GradleRoot + "/bin:/usr/bin",
					"HOME=" + source + "/.build/user",
					"JAVA_HOME=" + linuxroot.JavaHome,
					"ANDROID_HOME=" + linuxroot.AndroidSDKRoot,
					"ANDROID_NDK_ROOT=" + linuxroot.NDKRoot,
					"NUCLEUS_SWIFT_SDKS=" + androidjni.SDKs,
					"NUCLEUS_ANDROID_SDKS=" + sdks,
					"NUCLEUS_GRADLE_INIT=/mnt/repositories.init.gradle",
				},
			}
			for revision := 0; revision <= edits; revision++ {
				want, action := "Beacon", name+".build"
				if revision > 0 {
					want = fmt.Sprintf("Beacon %d", revision)
					action = fmt.Sprintf("%s.edit%d", name, revision)
					if err := os.WriteFile(filepath.Join(work, "Android/assets/beacon.txt"), []byte(want), 0644); err != nil {
						return nil, err
					}
				}
				if err := env.Execute(ctx, []task.Action{{Name: action, Command: cmd}}); err != nil {
					return nil, err
				}
				path := APK(dir, revision)
				if err := os.Rename(filepath.Join(work, ".build/android/Beacon-debug.apk"), path); err != nil {
					return nil, err
				}
				if err := checkBeacon(path, want); err != nil {
					return nil, err
				}
			}
			record := filepath.Join(dir, "passed")
			return map[string]string{"record": record}, os.WriteFile(record, []byte("passed\n"), 0644)
		}})
}
