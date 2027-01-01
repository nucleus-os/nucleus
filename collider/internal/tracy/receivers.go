// Package tracy builds Tracy's receivers, the capture and CSV export tools
// collider run --profile records and summarizes a session with.
package tracy

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const recipe = identity.Module + "/internal/tracy"

// Gitlink pins the Tracy commit both the client the runtime compiles in and
// these receivers build from, so their protocols agree.
const Gitlink = "third-party/tracy"

// Remote is the upstream of the gitlink.
const Remote = "https://github.com/bitmeadowhq/tracy.git"

// dependency is a source archive Tracy's CMake would download through CPM;
// the build hands CPM the verified, extracted copy instead.
type dependency struct{ name, url, sha256, directory string }

// The versions Tracy's cmake/vendor.cmake pins at the gitlink's commit.
// Capstone is Tracy's pinned release too: Tracy uses Capstone 6's AArch64
// API, which the distribution's Capstone 5 lacks.
var dependencies = []dependency{
	{"capstone", "https://github.com/capstone-engine/capstone/archive/refs/tags/6.0.0-Alpha11.tar.gz",
		"635bc456097c3cfe69da28bfeb196a5e1d0b7631accb2ddaf7cd00cb587957bb", "capstone-6.0.0-Alpha11"},
	{"zstd", "https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz",
		"eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3", "zstd-1.5.7"},
	{"PPQSort", "https://github.com/GabTux/PPQSort/archive/refs/tags/v1.0.6.tar.gz",
		"12d9c05363fa3d36f4916a78f1c7e237748dfe111ef44b8b7a7ca0f3edad44da", "PPQSort-1.0.6"},
	{"json", "https://github.com/nlohmann/json/releases/download/v3.12.0/json.tar.xz",
		"42f6e95cad6ec532fd372391373363b62a14af6d771056dbfc86160e6dfff7aa", "json"},
	// PPQSort's own CMakeLists adds this through CPM.
	{"PackageProject.cmake", "https://github.com/TheLartians/PackageProject.cmake/archive/refs/tags/v1.11.1.tar.gz",
		"63f07c6814e9e39e0a21131be0a8093507bd9b0c5d3ff6ca113cb890a26f6ed2", "PackageProject.cmake-1.11.1"},
}

// cpmBootstrap is the CPM.cmake PPQSort's cmake/CPM.cmake downloads into
// the CPM source cache, which the build sets to cpmCache under its build
// directory. CMake skips a download whose file already exists with the
// expected hash, so the build places the verified copy there.
var cpmBootstrap = struct{ url, sha256, path string }{
	"https://github.com/cpm-cmake/CPM.cmake/releases/download/v0.38.7/CPM.cmake",
	"83e5eb71b2bbb8b1f2ad38f1950287a057624e385c238f6087f94cdfc44af9c5",
	cpmCache + "/cpm/CPM_0.38.7.cmake",
}

// cpmCache is the CPM source cache, relative to a receiver's build
// directory. Every dependency comes from a vendored source, so the cache
// holds only the bootstrap.
const cpmCache = ".cpm-cache"

// receivers are Tracy's tool directories and the executables the tree's bin
// directory holds from them.
var receivers = []struct{ directory, executable string }{
	{"capture", Capture},
	{"csvexport", Export},
}

// The receivers' paths in the tree.
const (
	Capture = "tracy-capture"
	Export  = "tracy-csvexport"
)

// Task builds the receivers on the Linux role into a "tree" output.
func Task() task.Task {
	const name = "tracy.receivers." + role.Linux
	arguments := []string{}
	for _, d := range dependencies {
		arguments = append(arguments, d.name+"="+d.sha256)
	}
	arguments = append(arguments, "CPM="+cpmBootstrap.sha256)
	// The receivers build with the distribution's Clang under CMake and
	// Ninja.
	return linuxroot.System.Reads(task.Task{
		Name:    name,
		Role:    role.Linux,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{Gitlink})
			if err != nil {
				return identity.Inputs{}, err
			}
			if _, err := commit(sources); err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{Arguments: arguments, Sources: sources}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{Gitlink})
			if err != nil {
				return nil, err
			}
			pinned, err := commit(sources)
			if err != nil {
				return nil, err
			}
			source := filepath.Join(directory, "tracy")
			if err := acquire.ExportCommit(ctx, Remote, pinned, source); err != nil {
				return nil, fmt.Errorf("acquire Tracy %s: %w", pinned, err)
			}
			// Tracy's build asks Git for the revision its tools report. The
			// export is no repository and the root holds nothing of the
			// checkout around it, so Tracy reports the revision as unknown.
			root, err := linuxroot.System.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			root.Write(directory)
			variables := []string{"PATH=/usr/bin", "HOME=" + process.Home, "CC=clang-21", "CXX=clang++-21"}
			command := func(dir, path string, args ...string) process.Command {
				return process.Command{Path: path, Args: args, Dir: dir, Env: variables, Isolated: true, Root: root}
			}
			downloads := make([]string, len(dependencies))
			for i, d := range dependencies {
				downloads[i] = filepath.Join(directory, filepath.Base(d.url))
				if err := acquire.Download(ctx, d.url, d.sha256, downloads[i]); err != nil {
					return nil, err
				}
			}
			var actions []task.Action
			for _, receiver := range receivers {
				// Each receiver configures against its own copy of the
				// dependencies, since CPM patches them in place.
				vendored := filepath.Join(directory, "vendored-"+receiver.directory)
				if err := os.Mkdir(vendored, 0755); err != nil {
					return nil, err
				}
				build := filepath.Join(directory, "build-"+receiver.directory)
				if err := os.MkdirAll(filepath.Join(build, filepath.Dir(cpmBootstrap.path)), 0755); err != nil {
					return nil, err
				}
				if err := acquire.Download(ctx, cpmBootstrap.url, cpmBootstrap.sha256, filepath.Join(build, cpmBootstrap.path)); err != nil {
					return nil, err
				}
				configure := []string{
					"-S", filepath.Join(source, receiver.directory), "-B", build,
					"-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release",
					// Portable receivers: no host CPU tuning, no host-found
					// linker or compiler cache, and Tracy's own Capstone,
					// from the vendored copy.
					"-DNO_ISA_EXTENSIONS=ON", "-DNO_LTO=ON", "-DNO_MOLD_LINKER=ON", "-DNO_CCACHE=ON",
					"-DDOWNLOAD_CAPSTONE=ON",
					"-DCPM_SOURCE_CACHE=" + filepath.Join(build, cpmCache),
				}
				var extracted []string
				for i, d := range dependencies {
					step := name + "." + receiver.directory + ".extract-" + d.name
					actions = append(actions, task.Action{Name: step, Command: command(vendored, "/usr/bin/tar", "-xf", downloads[i])})
					extracted = append(extracted, step)
					configure = append(configure, "-DCPM_"+d.name+"_SOURCE="+filepath.Join(vendored, d.directory))
				}
				configureStep := name + "." + receiver.directory + ".configure"
				actions = append(actions,
					task.Action{Name: configureStep, After: extracted, Command: command(directory, "/usr/bin/cmake", configure...)},
					task.Action{Name: name + "." + receiver.directory + ".compile", After: []string{configureStep},
						Command: command(directory, "/usr/bin/cmake", "--build", build)},
				)
			}
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			stage := filepath.Join(directory, "stage", "bin")
			if err := os.MkdirAll(stage, 0755); err != nil {
				return nil, err
			}
			for _, receiver := range receivers {
				data, err := os.ReadFile(filepath.Join(directory, "build-"+receiver.directory, receiver.executable))
				if err != nil {
					return nil, err
				}
				if err := os.WriteFile(filepath.Join(stage, receiver.executable), data, 0755); err != nil {
					return nil, err
				}
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(filepath.Dir(stage), output)
		},
	})
}

func commit(sources []identity.Source) (string, error) {
	for _, source := range sources {
		if source.Path == Gitlink && source.Mode == "160000" {
			return source.Object, nil
		}
	}
	return "", fmt.Errorf("%s is not a pinned gitlink", Gitlink)
}
