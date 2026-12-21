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
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpmstage"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// SDKConsumer cross-links a clean SwiftPM package without mounting the checkout.
func SDKConsumer(producer string) task.Task {
	const name = "test.android-sdk.linux-x86_64"
	const fixture = "collider/internal/android/testdata/consumer"
	return androidjni.Environment.Reads(task.Task{
		Name: name, Role: role.Linux, Recipe: recipe, Needs: []string{producer}, Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			files, err := identity.GitSources(ctx, env.Workspace, []string{fixture})
			if err != nil {
				return identity.Inputs{}, err
			}
			tree, err := env.Digest(producer, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			sdk, err := androidjni.ReadSwiftSDK(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{Sources: files, Consumed: map[string]string{"sdk": tree}, Arguments: []string{triple, sdk.Archive.SHA256}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			tree, err := env.Tree(ctx, producer)
			if err != nil {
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
			var libraries []string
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
				libraries = append(libraries, filepath.Join(project, "libProbe.so"))
				const work = "/mnt/consumer"
				args := []string{"build", "--scratch-path", work + "/build", "--disable-automatic-resolution", "--swift-sdks-path", androidjni.SDKs, "--swift-sdk", triple, "--product", "Probe", "-c", mode,
					"-Xswiftc", "-I/mnt/sdk/Modules", "-Xswiftc", "-Xfrontend", "-Xswiftc", "-entry-point-function-name", "-Xswiftc", "-Xfrontend", "-Xswiftc", "Probe_main"}

				cmd := chain.Command(chain.Swift, work, args...)
				cmd.Root = root.With(process.Bind{Source: chain.Installed.Path, Target: androidjni.SDKs}, process.Bind{Source: tree, Target: "/mnt/sdk"}, process.Bind{Source: project, Target: work, Writable: true})
				compile := name + "." + mode
				actions = append(actions, task.Action{Name: compile, Command: cmd})
				link, err := chain.SharedLink(work+"/libProbe.so", work+"/Probe.map")
				if err != nil {
					return nil, err
				}
				app := filepath.Join(work, "build", "out", "Products", configuration+"-android-aarch64", "libProbe.a")
				// Keep the app positional for Swift autolinking. Forward the
				// entire SDK group together so the driver preserves its order.
				link = append(link, app, "-L/mnt/sdk", "-Xlinker", "--whole-archive",
					"-Xlinker", "/mnt/sdk/libNucleus.a", "-Xlinker", "--no-whole-archive",
					"-Xlinker", "-u", "-Xlinker", "Probe_main", "-Xlinker", "@/mnt/sdk/Nucleus.autolink", "-lSwiftJava", "-landroid", "-lvulkan", "-llog", "-lm", "-lz", "-ldl", "-lc++_shared", "-Xlinker", "-z", "-Xlinker", "defs")
				final := chain.Command(filepath.Join(chain.Usr, "bin", "swiftc"), work, link...)
				final.Root = cmd.Root
				actions = append(actions, task.Action{Name: compile + ".link", After: []string{compile}, Command: final})
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, fmt.Errorf("isolated SwiftPM consumer: %w", err)
			}
			for _, lib := range libraries {
				if err := androidjni.CheckLinkMap(filepath.Join(filepath.Dir(lib), "Probe.map")); err != nil {
					return nil, err
				}
				if err := checkConsumer(lib); err != nil {
					return nil, fmt.Errorf("%s: %w", lib, err)
				}
			}
			record := filepath.Join(dir, "passed")
			return map[string]string{"record": record}, os.WriteFile(record, []byte("passed\n"), 0644)
		},
	})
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
	if !slices.ContainsFunc(local, func(s elf.Symbol) bool { return s.Name == "Probe_main" && s.Section != elf.SHN_UNDEF }) {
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
