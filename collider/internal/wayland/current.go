package wayland

import (
	"context"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// One verified release supplies the client protocol scanner and the
// independent current-library test lane. Applications use the system client.
const (
	currentVersion = "1.26.0"
	currentSHA256  = "64176eaa46e4969903e286f8e5ef8331affc17fdf03ac9b58381d2b23162b7a3"
)

// Baseline exercises the supported distribution ABI even on hosts that
// already provide a newer client. Only Current publishes a scanner.
func Baseline(name string) task.Task {
	return buildRelease(name, "1.24.0", "82892487a01ad67b334eca83b54317a7c86a03a89cfadacfef5211f11a5d0536", false)
}

// SurfaceRelease covers the first per-commit release protocol, before
// registry withdrawal acknowledgements were introduced.
func SurfaceRelease(name string) task.Task {
	return buildRelease(name, "1.25.0", "c065f040afdff3177680600f249727e41a1afc22fccf27222f15f5306faa1f03", false)
}

func Current(name string) task.Task {
	return buildRelease(name, currentVersion, currentSHA256, true)
}

func buildRelease(name, version, checksum string, publishScanner bool) task.Task {
	outputs := []string{"tree"}
	if publishScanner {
		outputs = append(outputs, "scanner")
	}
	// The release builds with the distribution's Clang against its expat
	// and libffi, under Meson and Ninja.
	return linuxroot.System.Reads(task.Task{
		Name:    name,
		Role:    role.Linux,
		Recipe:  recipe,
		Outputs: outputs,
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{version, checksum}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			release := "wayland-" + version
			download := filepath.Join(directory, release+".tar.xz")
			url := "https://gitlab.freedesktop.org/wayland/wayland/-/releases/" + version + "/downloads/" + release + ".tar.xz"
			if err := acquire.Download(ctx, url, checksum, download); err != nil {
				return nil, err
			}
			// The cursor library compiles its prefix in. Configure for the
			// system's and stage the installation, so the libraries are the
			// same wherever the task runs.
			build, staged := filepath.Join(directory, "build"), filepath.Join(directory, "staged")
			prefix := filepath.Join(staged, "usr")
			root, err := linuxroot.System.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			root.Write(directory)
			variables := []string{"PATH=/usr/bin", "HOME=" + process.Home, "CC=clang-21"}
			command := func(path string, args ...string) process.Command {
				return process.Command{Path: path, Args: args, Dir: directory, Env: variables, Isolated: true, Root: root}
			}
			if err := env.Execute(ctx, []task.Action{
				{Name: name + ".extract", Command: command("/usr/bin/tar", "-xJf", download)},
				{Name: name + ".configure", After: []string{name + ".extract"}, Command: command("/usr/bin/meson",
					"setup", build, release, "--prefix=/usr", "--libdir=lib", "--buildtype=release",
					"-Dtests=false", "-Ddocumentation=false", "-Ddtd_validation=false", "-Dscanner=true")},
				{Name: name + ".compile", After: []string{name + ".configure"}, Command: command("/usr/bin/meson", "compile", "-C", build)},
				{Name: name + ".install", After: []string{name + ".compile"}, Command: command("/usr/bin/meson", "install", "-C", build, "--no-rebuild", "--destdir", staged)},
			}); err != nil {
				return nil, err
			}
			products := map[string]string{"tree": filepath.Join(directory, "tree.tar")}
			if publishScanner {
				products["scanner"] = filepath.Join(directory, "wayland-scanner")
				if err := os.Rename(filepath.Join(prefix, "bin", "wayland-scanner"), products["scanner"]); err != nil {
					return nil, err
				}
			}
			// Only the libraries load in place of the system's.
			for _, unused := range []string{"bin", "include", "share", filepath.Join("lib", "pkgconfig")} {
				if err := os.RemoveAll(filepath.Join(prefix, unused)); err != nil {
					return nil, err
				}
			}
			return products, archive.Write(prefix, products["tree"])
		},
	})
}
