// Package hermes builds the Hermes JavaScript runtime and its compilers from
// the pinned gitlink with upstream's CMake, one tree per role, and checks
// each tree through a consumer that links it.
package hermes

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Gitlink pins the fork's commit: the revision NitroUI's nitro-hermes builds.
const Gitlink = "third-party/hermes"

// Remote holds the fork.
const Remote = "https://github.com/bitmeadowhq/hermes.git"

// ReleaseVersion is the release string nitro-hermes gives the pinned
// revision. The runtime and both compilers report it.
const ReleaseVersion = "260318099.0.0"

// The tree's files, beside include/.
const (
	Archive        = "lib/libBitmeadowHermes.a"
	Compiler       = "bin/hermesc"
	StaticCompiler = "bin/shermes"
)

const recipe = identity.Module + "/internal/hermes"

// macOSCMake is Kitware's build of the CMake release the Linux role's
// distribution packages, so both roles configure with one version.
var macOSCMake = struct{ url, sha256, executable string }{
	"https://github.com/Kitware/CMake/releases/download/v4.2.3/cmake-4.2.3-macos-universal.tar.gz",
	"c2302d3e9c48daabee5ea7c4db4b2b93b989bcc89dae8b760880e00120641b5b",
	"cmake-4.2.3-macos-universal/CMake.app/Contents/bin/cmake",
}

// Platform is one role's build.
type Platform struct {
	Role string
	// Environment is the root a Linux build runs in. A Mac's runs under the
	// role's Xcode.
	Environment *linuxroot.Environment
	// Intl builds ECMA-402 over the operating system's locale data.
	Intl bool
}

// Linux builds with the distribution's Clang against libstdc++, the C++
// library the Linux Skia prebuilt and the Swift toolchain use.
var Linux = Platform{Role: role.Linux, Environment: &linuxroot.System}

// MacOS builds with the role's Xcode. Its Intl reads ICU's data through
// Foundation.
var MacOS = Platform{Role: role.MacOS, Intl: true}

// Release names a role's release flavor, which carries no debugger.
func Release(platform Platform) string { return "hermes.release." + platform.Role }

// options are upstream's CMake options every role builds with: no JIT, no
// Boost.Context, and none of upstream's test suite.
//
// shermes can compile a unit to a program itself, and for that it embeds the
// compiler that built it and the build's include and library directories.
// The tree's users compile the C it emits with their own toolchain, so it
// keeps the compiler's PATH name and no directory: otherwise every build
// host's paths would be in the product.
var options = []string{
	"-DCMAKE_BUILD_TYPE=Release",
	"-DHERMES_RELEASE_VERSION=" + ReleaseVersion,
	"-DHERMES_ENABLE_DEBUGGER=OFF",
	"-DHERMESVM_ALLOW_JIT=0",
	"-DHERMES_ALLOW_BOOST_CONTEXT=0",
	"-DHERMES_ENABLE_TEST_SUITE=OFF",
	"-DSHERMES_CC=cc",
	"-DSHERMES_CC_INCLUDE_PATH=",
	"-DSHERMES_CC_LIB_PATH=",
}

// targets are what the tree takes from the build: the VM with the internal
// Static Hermes unit, JSI, and the two compilers.
var targets = []string{"hermesvm_a", "jsi", "hermesc", "shermes"}

func (platform Platform) options() []string {
	intl := "-DHERMES_ENABLE_INTL=OFF"
	if platform.Intl {
		intl = "-DHERMES_ENABLE_INTL=ON"
	}
	return append(append([]string{}, options...), intl)
}

// toolchain is what a role's actions run with.
type toolchain struct {
	root      *process.Root
	variables []string
	cc, cxx   string
	cmake     string
	// configure names the compilers and the SDK to CMake.
	configure []string
	// compile and link are what a consumer adds to each of its own commands.
	compile, link []string
	// merge returns the command that joins static archives into output.
	merge func(output string, inputs ...string) (string, []string)
	// maps are the prefixes a compiler replaces in what it writes, so a
	// product names no host's directories.
	maps []string
}

// open returns the role's toolchain for actions that own directory.
func (platform Platform) open(ctx context.Context, env *task.Env, directory string) (toolchain, error) {
	maps := []string{directory + "=hermes"}
	if platform.Environment != nil {
		root, err := platform.Environment.Root(ctx, env)
		if err != nil {
			return toolchain{}, err
		}
		root.Write(directory)
		cc, cxx := "/usr/bin/clang-21", "/usr/bin/clang++-21"
		return toolchain{
			root: root, variables: []string{"PATH=/usr/bin", "HOME=" + process.Home},
			cc: cc, cxx: cxx, cmake: "/usr/bin/cmake",
			configure: []string{"-DCMAKE_C_COMPILER=" + cc, "-DCMAKE_CXX_COMPILER=" + cxx},
			merge: func(output string, inputs ...string) (string, []string) {
				// L adds the members of each archive, and D writes no
				// times or owners.
				return "/usr/bin/llvm-ar-21", append([]string{"qcsLD", output}, inputs...)
			},
			maps: maps,
		}, nil
	}
	xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
	if err != nil {
		return toolchain{}, err
	}
	root, variables, err := xcode.Action(directory)
	if err != nil {
		return toolchain{}, err
	}
	libtool, err := xcode.Tool("libtool")
	if err != nil {
		return toolchain{}, err
	}
	bin := filepath.Join(xcode.Toolchain(), "bin")
	cc, cxx := filepath.Join(bin, "clang"), filepath.Join(bin, "clang++")
	minimum := strings.TrimPrefix(macroot.Target, "arm64-apple-macos")
	return toolchain{
		// Apple's archivers stamp member times unless ZERO_AR_DATE is set.
		root: root, variables: append(variables, "ZERO_AR_DATE=1"),
		cc: cc, cxx: cxx,
		cmake: filepath.Join(directory, filepath.FromSlash(macOSCMake.executable)),
		configure: []string{
			"-DCMAKE_C_COMPILER=" + cc, "-DCMAKE_CXX_COMPILER=" + cxx,
			"-DCMAKE_OSX_SYSROOT=" + xcode.SDK, "-DCMAKE_OSX_ARCHITECTURES=arm64",
			"-DCMAKE_OSX_DEPLOYMENT_TARGET=" + minimum,
		},
		compile: []string{"-target", macroot.Target},
		// The Intl backend reads locale data through Foundation.
		link: []string{"-target", macroot.Target, "-framework", "Foundation", "-framework", "CoreFoundation"},
		merge: func(output string, inputs ...string) (string, []string) {
			return libtool, append([]string{"-static", "-no_warning_for_no_symbols", "-o", output}, inputs...)
		},
		maps: append(maps, xcode.Map()),
	}, nil
}

func (tools toolchain) command(directory, path string, args ...string) process.Command {
	return process.Command{Path: path, Args: args, Dir: directory, Env: tools.variables, Isolated: true, Root: tools.root}
}

// sequence chains a task's actions, each after the one before it.
type sequence struct {
	name    string
	actions []task.Action
}

func (s *sequence) step(label, class string, command process.Command) *task.Action {
	action := task.Action{Name: s.name + "." + label, Class: class, Command: command}
	if len(s.actions) > 0 {
		action.After = []string{s.actions[len(s.actions)-1].Name}
	}
	s.actions = append(s.actions, action)
	return &s.actions[len(s.actions)-1]
}

// Build builds a role's release tree: the merged static archive, the public
// headers, and the compilers. Its key reads only the gitlink, so a hit
// needs no Hermes checkout.
func Build(platform Platform) task.Task {
	name := Release(platform)
	build := task.Task{
		Name: name, Role: platform.Role, Recipe: recipe, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{Gitlink})
			if err != nil {
				return identity.Inputs{}, err
			}
			if _, err := commit(sources); err != nil {
				return identity.Inputs{}, err
			}
			inputs := identity.Inputs{Arguments: append(platform.options(), targets...), Sources: sources}
			if platform.Environment == nil {
				inputs.Tools = map[string]string{"cmake": macOSCMake.sha256, "ninja": skia.MacOSNinja.SHA256}
			}
			return inputs, nil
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
			source, out := filepath.Join(directory, "source"), filepath.Join(directory, "build")
			if err := acquire.ExportCommit(ctx, Remote, pinned, source); err != nil {
				return nil, fmt.Errorf("acquire Hermes %s: %w", pinned, err)
			}
			tools, err := platform.open(ctx, env, directory)
			if err != nil {
				return nil, err
			}
			configure := []string{"-S", source, "-B", out, "-G", "Ninja"}
			steps := sequence{name: name}
			if platform.Environment == nil {
				// A Mac holds neither CMake nor Ninja: the role pins both.
				packed := filepath.Join(directory, "cmake.tar.gz")
				if err := acquire.Download(ctx, macOSCMake.url, macOSCMake.sha256, packed); err != nil {
					return nil, fmt.Errorf("acquire CMake: %w", err)
				}
				ninja := filepath.Join(directory, "bin", skia.MacOSNinja.Member)
				if err := skia.MacOSNinja.Install(ctx, ninja); err != nil {
					return nil, fmt.Errorf("acquire Ninja: %w", err)
				}
				steps.step("cmake", task.Acquire, tools.command(directory, "/usr/bin/tar", "-xzf", packed))
				configure = append(configure, "-DCMAKE_MAKE_PROGRAM="+ninja)
			}
			flags := make([]string, len(tools.maps))
			for i, prefix := range tools.maps {
				flags[i] = "-ffile-prefix-map=" + prefix
			}
			configure = append(configure, platform.options()...)
			configure = append(configure, tools.configure...)
			configure = append(configure,
				"-DCMAKE_C_FLAGS="+strings.Join(flags, " "), "-DCMAKE_CXX_FLAGS="+strings.Join(flags, " "))
			steps.step("configure", task.Generate, tools.command(directory, tools.cmake, configure...))
			steps.step("build", task.Compile,
				tools.command(directory, tools.cmake, append([]string{"--build", out, "--target"}, targets...)...)).Exclusive = true
			stage := filepath.Join(directory, "stage")
			if err := os.MkdirAll(filepath.Join(stage, filepath.Dir(Archive)), 0755); err != nil {
				return nil, err
			}
			merge, arguments := tools.merge(filepath.Join(stage, filepath.FromSlash(Archive)),
				filepath.Join(out, "lib", "libhermesvm_a.a"), filepath.Join(out, "jsi", "libjsi.a"))
			steps.step("archive", task.Compile, tools.command(directory, merge, arguments...))
			// A unit shermes compiles includes static_h.h. The compiler
			// lists what that reads, which is all of Hermes's own headers
			// the tree needs beyond the public ones.
			listed := filepath.Join(directory, "unit-headers.d")
			steps.step("headers", task.Generate, tools.command(directory, tools.cc, append(append([]string{}, tools.compile...),
				"-x", "c", "-DNDEBUG", "-M", "-MF", listed,
				"-I", filepath.Join(source, "include"), "-I", filepath.Join(out, "lib", "config"),
				filepath.Join(source, "include", "hermes", "VM", "static_h.h"))...))
			if err := env.Execute(ctx, steps.actions); err != nil {
				return nil, err
			}
			if err := stageHeaders(source, out, listed, filepath.Join(stage, "include")); err != nil {
				return nil, err
			}
			for _, program := range []string{Compiler, StaticCompiler} {
				built := filepath.Join(out, filepath.FromSlash(program))
				if err := copyFile(built, filepath.Join(stage, filepath.FromSlash(program)), 0755); err != nil {
					return nil, err
				}
			}
			tree := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	}
	if platform.Environment != nil {
		return platform.Environment.Reads(build)
	}
	build.Tools = []string{"xcode"}
	return build
}

// commit reads the Hermes commit the checkout pins.
func commit(sources []identity.Source) (string, error) {
	for _, source := range sources {
		if source.Path == Gitlink && source.Mode == "160000" {
			return source.Object, nil
		}
	}
	return "", fmt.Errorf("%s is not a pinned gitlink", Gitlink)
}
