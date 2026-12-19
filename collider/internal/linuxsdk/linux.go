// Package linuxsdk stages the prebuilt Linux SDK: one XCFramework that holds
// the public interfaces and one static archive of Nucleus, Skia and their
// bridges.
package linuxsdk

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/notices"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/slang"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const (
	clang    = "/usr/bin/clang++-21"
	ar       = "/usr/bin/llvm-ar-21"
	objcopy  = "/usr/bin/llvm-objcopy-21"
	swiftLib = "usr/lib/swift/linux"

	// library is the archive's link name. The manifest's binary target
	// names a linker script, and code is the archive that script names.
	library = "NucleusLinux"
	code    = "NucleusCode"
	// linkTarget is the source target every product also lists. It imports
	// the Swift modules whose libraries the archive needs.
	linkTarget = "NucleusLink"
)

// environment holds the distribution's LLVM tools, the system libraries the
// stubs describe and the Swift toolchain.
var environment = linuxroot.Environment{Layers: linuxroot.System.Layers, Mounts: linuxroot.Compile.Mounts}

// interopLibraries are the toolchain's C++ interoperability libraries. A
// toolchain keeps them out of the directory a static runtime links from, so
// the SDK carries them.
var interopLibraries = []string{"swiftCxx", "swiftCxxStdlib"}

// runtimeLibraries are the Swift libraries the archive calls. The linker
// finds each in the runtime the application selects, dynamic or static.
var runtimeLibraries = []string{
	"swiftCore", "swift_Concurrency", "swift_StringProcessing", "swiftGlibc", "swiftDispatch", "dispatch", "BlocksRuntime",
	"swiftObservation", "swiftSynchronization", "Foundation", "FoundationEssentials", "FoundationInternationalization", "_FoundationICU",
}

// script is the linker script that is the declared library. The default
// linker reads an archive once, so the group lets the archive and the
// Swift libraries resolve each other whatever their order. An application
// loads only the system libraries it reaches.
func script() string {
	flags := func(names []string) string { return "-l" + strings.Join(names, " -l") }
	var stubs []string
	for _, name := range systemLibraries {
		stubs = append(stubs, stubName(name))
	}
	return fmt.Sprintf("/* GNU ld script */\nEXTERN ( %s )\nGROUP ( -l%s %s %s AS_NEEDED ( %s ) )\n",
		sdklayout.ProcessorCheck, code, flags(interopLibraries), flags(runtimeLibraries), flags(stubs))
}

// info declares the library. Swift Build places what DebugSymbolsPath holds
// beside it, which is how the archive the script names gets there.
const info = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>AvailableLibraries</key><array><dict>
<key>BinaryPath</key><string>lib` + library + `.a</string>
<key>DebugSymbolsPath</key><string>link</string>
<key>LibraryIdentifier</key><string>linux-x86_64</string>
<key>LibraryPath</key><string>lib` + library + `.a</string>
<key>SupportedArchitectures</key><array><string>x86_64</string></array>
<key>SupportedPlatform</key><string>linux</string>
</dict></array>
<key>CFBundlePackageType</key><string>XFWK</string>
<key>XCFrameworkFormatVersion</key><string>1.0</string>
</dict></plist>
`

// section declares the package for binaries, the archive's and Slang's.
func section(products []string, binaries ...string) string {
	declared := []string{`.plugin(name: "NucleusShaders", targets: ["NucleusShaders"])`}
	for _, product := range products {
		declared = append(declared, fmt.Sprintf(".library(name: %q, targets: [%q, %q])", product, library, linkTarget))
	}
	targets := append(slices.Clone(binaries),
		fmt.Sprintf(".target(name: %q, swiftSettings: [.interoperabilityMode(.Cxx)], linkerSettings: [.linkedLibrary(\"stdc++\")])", linkTarget),
		fmt.Sprintf(".plugin(name: \"NucleusShaders\", capability: .buildTool(), dependencies: [%q])", sdk.Slang.Target))
	return fmt.Sprintf("let sdkProducts: [Product] = [%s]\nlet sdkDependencies: [Package.Dependency] = []\nlet sdkTargets: [Target] = [\n    %s\n]\n",
		strings.Join(declared, ", "), strings.Join(targets, ",\n    "))
}

// Slice assembles the Linux SDK package from build's objects, the public
// interfaces and the Skia prebuilt that task prebuilt produces.
func Slice(build framework.Build, name, prebuilt string) task.Task {
	products := sdk.Products(build.Graph, framework.Linux)
	var objects, interfaces []string
	for _, unit := range build.Graph.Closure(products, framework.Linux) {
		module := build.Graph.Module(unit)
		producer := build.CompileTask(unit)
		if module.Kind != framework.SystemLibrary {
			objects = append(objects, producer)
		}
		if module.Public {
			interfaces = append(interfaces, producer)
		}
	}
	needs := slices.Clone(objects)
	for _, producer := range interfaces {
		if !slices.Contains(needs, producer) {
			needs = append(needs, producer)
		}
	}
	local := section(products, sdk.Linux.LocalBinary(), sdk.Slang.LocalBinary())
	sources := func(ctx context.Context, env *task.Env) (sdk.SourcePackage, error) {
		if err := notices.CheckSDK(env.Workspace, build.Graph, framework.Linux, products); err != nil {
			return sdk.SourcePackage{}, err
		}
		return sdk.ResolveSourcePackage(ctx, env.Workspace, build.Graph, framework.Linux, nil, []string{sdk.PackageFiles})
	}
	return environment.Reads(task.Task{
		Name: name, Role: role.Linux, Recipe: identity.Module + "/internal/linuxsdk",
		Needs: append(needs, prebuilt, slang.Linux), Outputs: []string{"package", "assets", "section"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			source, err := sources(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			terms, err := identity.GitSources(ctx, env.Workspace, notices.Inputs(notices.SDK))
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{}
			for slot, producers := range map[string][]string{
				"objects": objects, "interface": interfaces, "tree": {prebuilt}, "archive": {slang.Linux},
			} {
				if err := framework.Consume(env, consumed, slot, producers...); err != nil {
					return identity.Inputs{}, err
				}
			}
			return identity.Inputs{Sources: append(source.Sources, terms...), Consumed: consumed, Arguments: []string{local}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			source, err := sources(ctx, env)
			if err != nil {
				return nil, err
			}
			pkg, assets := filepath.Join(directory, "package"), filepath.Join(directory, "assets")
			if err := source.Stage(pkg, []byte(sdk.Manifest([]sdk.Part{{OS: sdk.Linux.OS, Section: local}}))); err != nil {
				return nil, err
			}
			if err := notices.Install(env.Workspace, pkg, notices.SDK); err != nil {
				return nil, err
			}
			bundle := filepath.Join(pkg, sdk.Linux.Bundle)
			contents := filepath.Join(bundle, "linux-x86_64")
			if err := os.MkdirAll(filepath.Join(contents, "link"), 0755); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(bundle, "Info.plist"), []byte(info), 0644); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(contents, "lib"+library+".a"), []byte(script()), 0644); err != nil {
				return nil, err
			}
			for _, producer := range interfaces {
				if err := placeInterface(ctx, env, producer, filepath.Join(directory, "interfaces", producer), contents); err != nil {
					return nil, err
				}
			}
			held, err := collect(ctx, env, objects, prebuilt, directory)
			if err != nil {
				return nil, err
			}
			if err := link(ctx, env, name, held, directory, contents); err != nil {
				return nil, err
			}

			if err := os.Mkdir(assets, 0755); err != nil {
				return nil, err
			}
			asset := filepath.Join(assets, sdk.Linux.Asset())
			if err := archive.WriteZip(bundle, asset); err != nil {
				return nil, err
			}
			checksum, err := sdk.SHA256File(asset)
			if err != nil {
				return nil, err
			}
			compiler, err := env.Fetch(ctx, slang.Linux, "archive")
			if err != nil {
				return nil, err
			}
			if err := sdk.ExtractBundle(compiler, pkg, slang.Bundle); err != nil {
				return nil, err
			}
			if err := sdk.CopyFile(compiler, filepath.Join(assets, sdk.Slang.Asset())); err != nil {
				return nil, err
			}
			compilerChecksum, err := sdk.SHA256File(compiler)
			if err != nil {
				return nil, err
			}
			remote := filepath.Join(directory, "section")
			text := section(products, sdk.Linux.RemoteBinary(checksum), sdk.Slang.RemoteBinary(compilerChecksum))
			if err := os.WriteFile(remote, []byte(text), 0644); err != nil {
				return nil, err
			}
			return sdk.PackageOutputs(pkg, assets, remote)
		},
	})
}

// placeInterface copies a public module's textual interface, the only form
// of a module the SDK carries.
func placeInterface(ctx context.Context, env *task.Env, producer, staging, contents string) error {
	tree, err := env.Fetch(ctx, producer, "interface")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(staging), 0755); err != nil {
		return err
	}
	if err := archive.Extract(tree, staging); err != nil {
		return err
	}
	found, err := filepath.Glob(filepath.Join(staging, "*.swiftinterface"))
	if err != nil {
		return err
	}
	placed := false
	for _, path := range found {
		name := filepath.Base(path)
		if strings.HasSuffix(name, ".package.swiftinterface") || strings.HasSuffix(name, ".private.swiftinterface") {
			continue
		}
		if err := sdk.CopyFile(path, filepath.Join(contents, name)); err != nil {
			return err
		}
		placed = true
	}
	if !placed {
		return fmt.Errorf("%s has no public interface", producer)
	}
	return nil
}

// collect reads every object of the frameworks and what they reach of Skia.
func collect(ctx context.Context, env *task.Env, producers []string, prebuilt, directory string) ([]object, error) {
	var frameworks, skia []object
	for _, producer := range producers {
		tree, err := env.Fetch(ctx, producer, "objects")
		if err != nil {
			return nil, err
		}
		staging := filepath.Join(directory, "objects", producer)
		if err := os.MkdirAll(filepath.Dir(staging), 0755); err != nil {
			return nil, err
		}
		if err := archive.Extract(tree, staging); err != nil {
			return nil, err
		}
		paths, err := filepath.Glob(filepath.Join(staging, "*.o"))
		if err != nil {
			return nil, err
		}
		module := strings.Split(producer, ".")[1]
		for _, path := range paths {
			data, err := os.ReadFile(path)
			if err != nil {
				return nil, err
			}
			o, err := readObject(module+"-"+filepath.Base(path), data)
			if err != nil {
				return nil, err
			}
			frameworks = append(frameworks, o)
		}
	}
	tree, err := env.Fetch(ctx, prebuilt, "tree")
	if err != nil {
		return nil, err
	}
	staging := filepath.Join(directory, "skia")
	if err := archive.Extract(tree, staging); err != nil {
		return nil, fmt.Errorf("unpack the Skia prebuilt: %w", err)
	}
	archives, err := filepath.Glob(filepath.Join(staging, "lib", "*.a"))
	if err != nil || len(archives) == 0 {
		return nil, fmt.Errorf("the Skia prebuilt has no static archives")
	}
	for _, path := range archives {
		members, err := readArchive(path)
		if err != nil {
			return nil, err
		}
		skia = append(skia, members...)
	}
	return append(frameworks, reachable(frameworks, skia)...), nil
}

// systemLibrary is the host path of the library a link name leads to. The
// native layer holds the link, and the runtime layer some of the libraries.
func systemLibrary(ctx context.Context, env *task.Env, name string) (string, error) {
	const libraries = "usr/lib/x86_64-linux-gnu"
	native, err := env.Environment(ctx, linuxroot.Native)
	if err != nil {
		return "", err
	}
	runtime, err := env.Environment(ctx, linuxroot.Runtime)
	if err != nil {
		return "", err
	}
	target, err := os.Readlink(filepath.Join(native, libraries, "lib"+name+".so"))
	if err != nil {
		return "", err
	}
	for _, tree := range []string{native, runtime} {
		path := filepath.Join(tree, libraries, target)
		if _, err := os.Stat(path); err == nil {
			return path, nil
		}
	}
	return "", fmt.Errorf("the environment holds no %s", target)
}

// link writes what the linker script names into contents/link and links all
// of it once with no symbol left over, so any part an application reaches
// resolves.
func link(ctx context.Context, env *task.Env, name string, objects []object, directory, contents string) error {
	staging, destination := filepath.Join(directory, "members"), filepath.Join(contents, "link")
	if err := os.Mkdir(staging, 0755); err != nil {
		return err
	}
	var members []string
	for _, o := range objects {
		if slices.Contains(members, o.name) {
			return fmt.Errorf("two objects are named %s", o.name)
		}
		members = append(members, o.name)
		if err := os.WriteFile(filepath.Join(staging, o.name), o.data, 0644); err != nil {
			return err
		}
	}
	write := func(name, text string) (string, error) {
		path := filepath.Join(staging, name)
		return path, os.WriteFile(path, []byte(text), 0644)
	}
	const check = "processor.o"
	response, err := write("members", strings.Join(append(members, check), "\n")+"\n")
	if err != nil {
		return err
	}
	checkSource, err := write("processor.c", processorSource)
	if err != nil {
		return err
	}
	var renamed strings.Builder
	for _, symbol := range sharedNames(objects) {
		fmt.Fprintf(&renamed, "%s nucleus_sdk_%s\n", symbol, symbol)
	}
	renames, err := write("renames", renamed.String())
	if err != nil {
		return err
	}

	root, err := environment.Root(ctx, env)
	if err != nil {
		return err
	}
	root.Write(directory)
	command := func(path string, args ...string) process.Command {
		return process.Command{Path: path, Args: args, Dir: staging, Env: []string{"PATH=/usr/bin", "HOME=" + process.Home}, Isolated: true, Root: root}
	}
	archived := filepath.Join(destination, "lib"+code+".a")
	actions := []task.Action{
		{Name: name + ".processor", Command: command(clang, "-x", "c", "-Os", "-fPIC", "-Wall", "-Werror", "-c", "-o", check, checkSource)},
		{Name: name + ".archive", After: []string{name + ".processor"}, Command: command(ar, "rcD", archived, "@"+response)},
		{Name: name + ".rename", After: []string{name + ".archive"}, Command: command(objcopy, "--redefine-syms="+renames, archived)},
	}
	ready := []string{name + ".rename"}

	needed := unresolved(objects)
	for _, system := range systemLibraries {
		path, err := systemLibrary(ctx, env, system)
		if err != nil {
			return err
		}
		s, err := readStub(path, needed)
		if err != nil {
			return err
		}
		source, err := write(system+".c", s.source)
		if err != nil {
			return err
		}
		args := []string{"-x", "c", "-shared", "-fPIC", "-nostdlib", "-fno-builtin", "-w", "-fuse-ld=lld", "-Wl,-s", "-Wl,-soname," + s.soname}
		if s.versions != "" {
			versions, err := write(system+".map", s.versions)
			if err != nil {
				return err
			}
			args = append(args, "-Wl,--version-script="+versions)
		}
		action := name + ".stub." + system
		args = append(args, "-o", filepath.Join(destination, "lib"+stubName(system)+".so"), source)
		actions = append(actions, task.Action{Name: action, Command: command(clang, args...)})
		ready = append(ready, action)
	}

	toolchain, err := env.Environment(ctx, linuxroot.Swift)
	if err != nil {
		return err
	}
	actions = append(actions, task.Action{Name: name + ".interop", Func: func(context.Context, io.Writer) error {
		for _, interop := range interopLibraries {
			file := "lib" + interop + ".a"
			if err := sdk.CopyFile(filepath.Join(toolchain, swiftLib, file), filepath.Join(destination, file)); err != nil {
				return err
			}
		}
		return nil
	}})
	ready = append(ready, name+".interop")
	actions = append(actions, task.Action{Name: name + ".check", After: ready, Command: command(clang,
		"-shared", "-fuse-ld=lld", "-Wl,-z,defs", "-o", filepath.Join(directory, "check.so"),
		"-L"+contents, "-L"+destination, "-L"+filepath.Join(linuxroot.SwiftRoot, swiftLib),
		"-Wl,--whole-archive", "-l"+code, "-Wl,--no-whole-archive", "-l"+library)})
	return env.Execute(ctx, actions)
}
