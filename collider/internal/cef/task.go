// Package cef packages CEF's official minimal binary distributions. Bitmeadow
// builds no Chromium: bindings/cef/distribution.json pins the release.
package cef

import (
	"bytes"
	"context"
	"debug/elf"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const recipe = identity.Module + "/internal/cef"

const (
	manifest  = "bindings/cef/distribution.json"
	origin    = "https://cef-builds.spotifycdn.com/"
	framework = "Chromium Embedded Framework.framework"
)

type distribution struct {
	CEFVersion         string   `json:"cefVersion"`
	CEFCommit          string   `json:"cefCommit"`
	ChromiumVersion    string   `json:"chromiumVersion"`
	ChromiumCommit     string   `json:"chromiumCommit"`
	LinuxHostLibraries []string `json:"linuxHostLibraries"`
	Targets            []target `json:"targets"`
}

type target struct {
	Name     string `json:"name"`
	Platform string `json:"platform"`
	SHA256   string `json:"sha256"`
}

func (pinned distribution) major() string {
	major, _, _ := strings.Cut(pinned.CEFVersion, ".")
	return major
}

// Distribution packages the pinned distribution for owner. On Linux the
// package drops the software Vulkan fallback, strips libcef.so's debug
// information, links Resources beside it, requires it to need only the
// declared host libraries, and links an external consumer against it. On
// macOS it drops the fallback from the framework and links and runs a
// consumer from an application bundle's layout.
func Distribution(name, owner string) task.Task {
	packaged := task.Task{
		Name:    name,
		Role:    owner,
		Recipe:  recipe,
		Outputs: []string{"distribution"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{manifest})
			return identity.Inputs{Sources: sources}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			var pinned distribution
			data, err := os.ReadFile(filepath.Join(env.Workspace, manifest))
			if err == nil {
				err = json.Unmarshal(data, &pinned)
			}
			if err != nil {
				return nil, fmt.Errorf("read %s: %w", manifest, err)
			}
			index := slices.IndexFunc(pinned.Targets, func(candidate target) bool { return candidate.Name == owner })
			if index < 0 {
				return nil, fmt.Errorf("%s pins no %s distribution", manifest, owner)
			}
			pin := pinned.Targets[index]
			base := "cef_binary_" + pinned.CEFVersion + "_" + pin.Platform + "_minimal"
			download := filepath.Join(directory, base+".tar.bz2")
			url := origin + strings.ReplaceAll(base, "+", "%2B") + ".tar.bz2"
			if err := acquire.Download(ctx, url, pin.SHA256, download); err != nil {
				return nil, err
			}
			unpacked := filepath.Join(directory, "unpacked")
			if err := archive.Extract(download, unpacked); err != nil {
				return nil, err
			}
			root := filepath.Join(unpacked, base)
			if err := pinned.checkReadme(root); err != nil {
				return nil, err
			}
			consumer := filepath.Join(directory, "consumer")
			if err := os.MkdirAll(consumer, 0755); err != nil {
				return nil, err
			}
			source := filepath.Join(consumer, "consumer.c")
			program := "#include \"include/cef_version_info.h\"\nint main(void) { return cef_version_info(0) == " + pinned.major() + " ? 0 : 1; }\n"
			if err := os.WriteFile(source, []byte(program), 0644); err != nil {
				return nil, err
			}
			if owner == role.Linux {
				err = packageLinux(ctx, env, name, directory, root, pinned.LinuxHostLibraries, consumer)
			} else {
				err = packageMacOS(ctx, env, name, directory, root, consumer)
			}
			if err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "distribution.tar")
			return map[string]string{"distribution": output}, archive.Write(root, output)
		},
	}
	if owner == role.Linux {
		// The distribution's LLVM strips the library and links the consumer.
		return linuxroot.System.Reads(packaged)
	}
	packaged.Tools = []string{"xcode"}
	return packaged
}

// checkReadme requires the distribution to state the pinned revisions.
func (pinned distribution) checkReadme(root string) error {
	readme, err := os.ReadFile(filepath.Join(root, "README.txt"))
	if err != nil {
		return err
	}
	for _, pin := range []string{
		"CEF Version:      " + pinned.CEFVersion, "@" + pinned.CEFCommit,
		"Chromium Version: " + pinned.ChromiumVersion, "@" + pinned.ChromiumCommit,
	} {
		if !bytes.Contains(readme, []byte(pin)) {
			return fmt.Errorf("the CEF README does not state %s", pin)
		}
	}
	return nil
}

func packageLinux(ctx context.Context, env *task.Env, name, directory, root string, hostLibraries []string, consumer string) error {
	tools, err := linuxroot.System.Root(ctx, env)
	if err != nil {
		return err
	}
	tools.Write(directory)
	command := func(path, dir string, args ...string) process.Command {
		return process.Command{Path: path, Args: args, Dir: dir, Env: []string{"PATH=/usr/bin", "HOME=" + process.Home}, Isolated: true, Root: tools}
	}
	release := filepath.Join(root, "Release")
	// Bitmeadow renders through the GPU or not at all.
	for _, fallback := range []string{"libvk_swiftshader.so", "vk_swiftshader_icd.json"} {
		if err := os.Remove(filepath.Join(release, fallback)); err != nil {
			return fmt.Errorf("remove the software Vulkan fallback: %w", err)
		}
	}
	library := filepath.Join(release, "libcef.so")
	executable := filepath.Join(consumer, "consumer")
	return env.Execute(ctx, []task.Action{
		// The official build carries full debug information.
		{Name: name + ".strip", Command: command("/usr/bin/llvm-strip-21", directory, "--strip-debug", library)},
		{
			Name: name + ".check", After: []string{name + ".strip"},
			Func: func(context.Context, io.Writer) error {
				if err := linkResources(root); err != nil {
					return err
				}
				return checkLibraries(library, hostLibraries)
			},
		},
		// The consumer is linked, not run: libcef.so needs desktop libraries
		// the builder does not carry.
		{
			Name: name + ".consumer", After: []string{name + ".check"},
			Command: command("/usr/bin/clang-21", consumer,
				"--target=x86_64-linux-gnu", "--ld-path=/usr/lib/llvm-21/bin/ld.lld", "-I", root, "consumer.c",
				"-L", release, "-Wl,-rpath,$ORIGIN", "-lcef", "-o", executable),
		},
		{
			Name: name + ".consumer-check", After: []string{name + ".consumer"},
			Func: func(context.Context, io.Writer) error {
				file, err := elf.Open(executable)
				if err != nil {
					return err
				}
				defer file.Close()
				if file.Machine != elf.EM_X86_64 {
					return fmt.Errorf("the CEF consumer is %s, not x86-64", file.Machine)
				}
				return nil
			},
		},
	})
}

// linkResources places CEF's resources beside libcef.so, where it looks.
func linkResources(root string) error {
	resources, err := os.ReadDir(filepath.Join(root, "Resources"))
	if err != nil {
		return err
	}
	for _, resource := range resources {
		if err := os.Symlink(filepath.Join("..", "Resources", resource.Name()), filepath.Join(root, "Release", resource.Name())); err != nil {
			return err
		}
	}
	return nil
}

// checkLibraries requires libcef.so to be x86-64 and to need only the host
// libraries the distribution declares and the loader.
func checkLibraries(library string, hostLibraries []string) error {
	file, err := elf.Open(library)
	if err != nil {
		return err
	}
	defer file.Close()
	if file.Machine != elf.EM_X86_64 {
		return fmt.Errorf("libcef.so is %s, not x86-64", file.Machine)
	}
	needed, err := file.ImportedLibraries()
	if err != nil {
		return err
	}
	allowed := append([]string{"ld-linux-x86-64.so.2"}, hostLibraries...)
	var undeclared []string
	for _, name := range needed {
		if !slices.Contains(allowed, name) {
			undeclared = append(undeclared, name)
		}
	}
	if len(undeclared) > 0 {
		return fmt.Errorf("libcef.so needs %s, which %s does not declare", strings.Join(undeclared, ", "), manifest)
	}
	return nil
}

func packageMacOS(ctx context.Context, env *task.Env, name, directory, root, consumer string) error {
	libraries := filepath.Join(root, "Release", framework, "Libraries")
	for _, fallback := range []string{"libvk_swiftshader.dylib", "vk_swiftshader_icd.json"} {
		if err := os.Remove(filepath.Join(libraries, fallback)); err != nil {
			return fmt.Errorf("remove the software Vulkan fallback: %w", err)
		}
	}
	// The framework's install name assumes an application bundle's layout.
	bundle := filepath.Join(consumer, "Consumer.app", "Contents")
	for _, directory := range []string{"MacOS", "Frameworks"} {
		if err := os.MkdirAll(filepath.Join(bundle, directory), 0755); err != nil {
			return err
		}
	}
	if err := os.Symlink(filepath.Join(root, "Release", framework), filepath.Join(bundle, "Frameworks", framework)); err != nil {
		return err
	}
	executable := filepath.Join(bundle, "MacOS", "consumer")
	// The role's compiler links the consumer by path, and the consumer
	// runs, under a profile that shows the task's directory, where the
	// distribution lies.
	xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
	if err != nil {
		return err
	}
	confined, variables, err := xcode.Action(directory)
	if err != nil {
		return err
	}
	clang, err := xcode.Tool("clang")
	if err != nil {
		return err
	}
	command := func(path string, args ...string) process.Command {
		return process.Command{Path: path, Args: args, Dir: consumer, Env: variables, Isolated: true, Root: confined}
	}
	link := []string{"-target", macroot.Target, "-isysroot", xcode.SDK, "-I", root, "consumer.c",
		"-F", filepath.Join(root, "Release"), "-framework", "Chromium Embedded Framework", "-o", executable}
	return env.Execute(ctx, []task.Action{
		{Name: name + ".consumer", Command: command(clang, link...)},
		{Name: name + ".consumer-run", After: []string{name + ".consumer"}, Command: command(executable)},
	})
}
