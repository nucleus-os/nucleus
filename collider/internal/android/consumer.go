package android

import (
	"context"
	"debug/elf"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/androidjni"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/javapackage"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdkarchive"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpmstage"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// SDKConsumer cross-links a clean SwiftPM package without mounting the checkout.
func SDKConsumer() task.Task {
	const producer = "android.sdk"
	const name = "test.android-sdk.linux-x86_64"
	const fixture = "collider/internal/android/testdata/consumer"
	return androidjni.Environment.Reads(task.Task{
		Name: name, Role: role.Linux, Recipe: recipe, Needs: []string{producer, "android.aar", "android.candidate"}, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			files, err := identity.GitSources(ctx, env.Workspace, []string{fixture, "LICENSE", javapackage.Source + "/LICENSE.txt", javapackage.Core + "/LICENSE.txt"})
			if err != nil {
				return identity.Inputs{}, err
			}
			inputs, err := candidateInputs(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			inputs.Sources = append(inputs.Sources, files...)
			inputs.Consumed["manifest"], err = env.Digest("android.candidate", "manifest")
			return inputs, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			tree, err := env.Tree(ctx, producer)
			if err != nil {
				return nil, err
			}
			manifest, err := env.Fetch(ctx, "android.candidate", "manifest")
			if err != nil {
				return nil, err
			}
			data, err := os.ReadFile(manifest)
			if err != nil {
				return nil, err
			}
			aar, err := env.Fetch(ctx, "android.aar", "aar")
			if err != nil {
				return nil, err
			}
			want, err := requirementsFor(env.Workspace)
			if err != nil {
				return nil, err
			}
			if err := verifyCandidate(data, want, tree, aar); err != nil {
				return nil, err
			}
			chain, err := androidjni.OpenToolchain(ctx, env)
			if err != nil {
				return nil, err
			}
			defer chain.Installed.Release()
			root, err := androidjni.Environment.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			files, err := identity.GitSources(ctx, env.Workspace, []string{fixture})
			if err != nil {
				return nil, err
			}
			var actions []task.Action
			var libraries, archives []string
			var release string
			var links []task.Action
			for _, configuration := range []string{"Debug", "Release"} {
				mode := strings.ToLower(configuration)
				project := filepath.Join(dir, mode)
				for _, file := range files {
					rel, err := filepath.Rel(fixture, file.Path)
					if err != nil {
						return nil, err
					}
					if err := swiftpmstage.CopyFile(filepath.Join(env.Workspace, file.Path), filepath.Join(project, rel), 0644); err != nil {
						return nil, err
					}
				}
				entry := filepath.Join(project, "Sources", "Probe", "NucleusEntry.swift")
				if err := os.WriteFile(entry, []byte(`import Nucleus
@MainActor @c(nucleus_application_main)
func nucleusApplicationMain() { Probe.main() }
`), 0644); err != nil {
					return nil, err
				}
				library := filepath.Join(project, hostSO)
				libraries = append(libraries, library)
				if mode == "release" {
					release = library
				}
				work := "/mnt/" + mode + "/consumer"
				args := []string{"build", "--scratch-path", work + "/build", "--disable-automatic-resolution", "--swift-sdks-path", androidjni.SDKs, "--swift-sdk", triple, "--product", "Probe", "-c", mode,
					"-Xswiftc", "-I/mnt/sdk/Modules", "-Xswiftc", "-Xfrontend", "-Xswiftc", "-entry-point-function-name", "-Xswiftc", "-Xfrontend", "-Xswiftc", "Probe_main"}

				cmd := chain.Command(chain.Swift, work, args...)
				cmd.Root = root.With(process.Bind{Source: chain.Installed.Path, Target: androidjni.SDKs}, process.Bind{Source: tree, Target: "/mnt/sdk"}, process.Bind{Source: project, Target: work, Writable: true})
				compile := name + "." + mode
				actions = append(actions, task.Action{Name: compile, Command: cmd})
				link, err := chain.SharedLink(work+"/"+hostSO, work+"/Probe.map")
				if err != nil {
					return nil, err
				}
				app := filepath.Join(work, "build", "out", "Products", configuration+"-android-aarch64", "libProbe.a")
				archives = append(archives, filepath.Join(project, strings.TrimPrefix(app, work+"/")))
				link = append(link, app, "-L/mnt/sdk", "/mnt/sdk/libNucleus.a",
					"-Xlinker", "/mnt/sdk/JNI.ld", "-Xlinker", "--version-script=/mnt/sdk/JNI.exports",
					"-lSwiftJava", "-landroid", "-lvulkan", "-llog", "-lm", "-lz", "-ldl", "-lc++_shared", "-Xlinker", "-z", "-Xlinker", "defs")
				final := chain.Command(filepath.Join(chain.Usr, "bin", "swiftc"), work, link...)
				final.Root = cmd.Root
				links = append(links, task.Action{Name: compile + ".link", Command: final})
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, fmt.Errorf("isolated SwiftPM consumer: %w", err)
			}
			for _, archive := range archives {
				objects, err := sdkarchive.ReadArchive(archive, sdkarchive.ReadELF)
				if err != nil {
					return nil, err
				}
				if err := checkEntry(objects); err != nil {
					return nil, err
				}
			}
			if err := env.Execute(ctx, links); err != nil {
				return nil, err
			}
			for _, lib := range libraries {
				if err := androidjni.CheckLinkMap(filepath.Join(filepath.Dir(lib), "Probe.map")); err != nil {
					return nil, err
				}
				if err := checkConsumer(lib); err != nil {
					return nil, fmt.Errorf("%s: %w", lib, err)
				}
			}
			stage := filepath.Join(dir, "runtime")
			if err := stageRuntime(stage, env.Workspace, release, tree, chain.SwiftUSR(), chain.NDKTree); err != nil {
				return nil, err
			}
			output := filepath.Join(dir, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(stage, output)
		},
	})
}

func checkEntry(objects []sdkarchive.Object) error {
	for _, name := range []string{"Probe_main", "nucleus_application_main"} {
		count := 0
		for _, object := range objects {
			if object.Defined[name] {
				count++
			}
		}
		if count != 1 {
			return fmt.Errorf("expected one application entry %s, found %d", name, count)
		}
	}
	return nil
}

func checkConsumer(path string) error {
	f, err := elf.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	needed, err := inspectELF(filepath.Base(path), f)
	if err != nil {
		return err
	}
	for _, dep := range []string{bridgeSO, "libswiftCore.so", "libvulkan.so"} {
		if !slices.Contains(needed, dep) {
			return fmt.Errorf("missing shared dependency %s", dep)
		}
	}
	local, err := f.Symbols()
	if err != nil {
		return err
	}
	if !slices.ContainsFunc(local, func(s elf.Symbol) bool { return s.Name == "nucleus_application_main" && s.Section != elf.SHN_UNDEF }) {
		return fmt.Errorf("missing application entry")
	}
	symbols, err := f.DynamicSymbols()
	if err != nil {
		return err
	}
	thunks := 0
	configure := false
	for _, sym := range symbols {
		if sym.Section == elf.SHN_UNDEF {
			continue
		}
		if elf.ST_BIND(sym.Info) == elf.STB_GLOBAL && sym.Name != "JNI_OnLoad" && !strings.HasPrefix(sym.Name, "Java_dev_nucleus_android_") {
			return fmt.Errorf("unexpected export %s", sym.Name)
		}
		for _, hook := range []string{"SmokeValue", "smokeValue", "armSurfaceLoss", "referenceHeld", "referenceStall", "releaseReferenceFrame", "selectApplication", "diagnosticValue", "runtimeVerificationValue"} {
			if strings.Contains(sym.Name, hook) {
				return fmt.Errorf("qualification export %s", sym.Name)
			}
		}
		if strings.HasPrefix(sym.Name, "Java_dev_nucleus_android_AndroidHost__") {
			thunks++
		}
		if sym.Name == "Java_dev_nucleus_android_NucleusNative_configureHost" {
			configure = true
		}
	}
	if !configure || thunks < minimumThunks {
		return fmt.Errorf("incomplete JNI exports (configureHost %t, %d thunks)", configure, thunks)
	}
	return nil
}
