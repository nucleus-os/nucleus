// Package cef packages CEF's official minimal binary distributions. Nucleus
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

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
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
	tools := []string{"xcode"}
	if owner == role.Linux {
		tools = []string{"clang-21", "libc6-dev", "lld-21", "llvm-21"}
	}
	return task.Task{
		Name:    name,
		Role:    owner,
		Recipe:  recipe,
		Outputs: []string{"distribution"},
		Tools:   tools,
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
				err = packageLinux(ctx, env, name, root, pinned.LinuxHostLibraries, consumer)
			} else {
				err = packageMacOS(ctx, env, name, root, consumer)
			}
			if err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "distribution.tar")
			return map[string]string{"distribution": output}, archive.Write(root, output)
		},
	}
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

func packageLinux(ctx context.Context, env *task.Env, name, root string, hostLibraries []string, consumer string) error {
	release := filepath.Join(root, "Release")
	// Nucleus renders through the GPU or not at all.
	for _, fallback := range []string{"libvk_swiftshader.so", "vk_swiftshader_icd.json"} {
		if err := os.Remove(filepath.Join(release, fallback)); err != nil {
			return fmt.Errorf("remove the software Vulkan fallback: %w", err)
		}
	}
	library := filepath.Join(release, "libcef.so")
	executable := filepath.Join(consumer, "consumer")
	return env.Execute(ctx, []task.Action{
		// The official build carries full debug information.
		{Name: name + ".strip", Command: process.Command{Path: "llvm-strip-21", Args: []string{"--strip-debug", library}, Isolated: true}},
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
			Command: process.Command{
				Path: "clang-21", Dir: consumer, Isolated: true,
				Args: []string{
					"--target=x86_64-linux-gnu", "--ld-path=/usr/lib/llvm-21/bin/ld.lld", "-I", root, "consumer.c",
					"-L", release, "-Wl,-rpath,$ORIGIN", "-lcef", "-o", executable,
				},
			},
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

func packageMacOS(ctx context.Context, env *task.Env, name, root, consumer string) error {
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
	link := []string{"--sdk", "macosx", "clang", "-I", root, "consumer.c",
		"-F", filepath.Join(root, "Release"), "-framework", "Chromium Embedded Framework", "-o", executable}
	return env.Execute(ctx, []task.Action{
		{Name: name + ".consumer", Command: process.Command{Path: "/usr/bin/xcrun", Args: link, Dir: consumer}},
		{Name: name + ".consumer-run", After: []string{name + ".consumer"}, Command: process.Command{Path: executable, Dir: consumer}},
	})
}
