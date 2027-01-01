// Package applesdk stages the prebuilt Apple SDK: one XCFramework that holds
// the public interfaces and one static archive of Bitmeadow, Skia and their
// bridges.
package applesdk

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/notices"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkarchive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// linkTarget is the source target every product also lists. A binary target
// cannot declare the system libraries the archive needs.
const linkTarget = "BitmeadowLink"

// platform is the slice's directory, and library its archive.
var (
	platform = "macos-arm64"
	library  = "lib" + sdk.MacOS.Target + ".a"
)

// metadata lists the archives Xcode selects by destination.
func metadata(entries ...string) string {
	return fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>AvailableLibraries</key><array>%s</array>
<key>CFBundlePackageType</key><string>XFWK</string>
<key>XCFrameworkFormatVersion</key><string>1.0</string>
</dict></plist>
`, strings.Join(entries, "\n"))
}

func libraryEntry(id, osName, archiveName string, simulator bool) string {
	var variant string
	if simulator {
		variant = "<key>SupportedPlatformVariant</key><string>simulator</string>\n"
	}
	return fmt.Sprintf(`<dict>
<key>BinaryPath</key><string>%[1]s</string>
<key>LibraryIdentifier</key><string>%[2]s</string>
<key>LibraryPath</key><string>%[1]s</string>
<key>SupportedArchitectures</key><array><string>arm64</string></array>
<key>SupportedPlatform</key><string>%[3]s</string>
%[4]s</dict>`, archiveName, id, osName, variant)
}

var info = metadata(libraryEntry(platform, "macos", library, false))

// systemLinks are the linker flags of the system libraries and frameworks
// the modules of products and Skia call.
func systemLinks(graph framework.Graph, products []string, target framework.Platform) ([]string, error) {
	flags := append([]string{"-lc++"}, framework.SkiaSystemLink(target)...)
	for _, name := range graph.Closure(products, target) {
		for _, setting := range graph.Module(name).Link {
			if len(setting.Platforms) == 0 || slices.Contains(setting.Platforms, target) {
				flags = append(flags, setting.Values...)
			}
		}
	}
	var links []string
	for i := 0; i < len(flags); i++ {
		link := []string{flags[i]}
		if flags[i] == "-framework" && i+1 < len(flags) {
			i++
			link = append(link, flags[i])
		} else if !strings.HasPrefix(flags[i], "-l") {
			return nil, fmt.Errorf("SwiftPM cannot carry linker flag %q in a dependency", flags[i])
		}
		if joined := strings.Join(link, " "); !slices.Contains(links, joined) {
			links = append(links, joined)
		}
	}
	return links, nil
}

// section declares the package for its binary.
func section(products, links []string, target, binary string, resources ...string) string {
	var declared, settings []string
	for _, product := range products {
		declared = append(declared, fmt.Sprintf(".library(name: %q, targets: [%q, %q])", product, target, linkTarget))
	}
	for _, link := range links {
		if name, ok := strings.CutPrefix(link, "-framework "); ok {
			settings = append(settings, fmt.Sprintf(".linkedFramework(%q)", name))
		} else {
			settings = append(settings, fmt.Sprintf(".linkedLibrary(%q)", strings.TrimPrefix(link, "-l")))
		}
	}
	var copies []string
	for _, file := range resources {
		copies = append(copies, fmt.Sprintf(".copy(%q)", file))
	}
	resourceSetting := ""
	if len(copies) > 0 {
		resourceSetting = "resources: [" + strings.Join(copies, ", ") + "], "
	}
	return fmt.Sprintf("let sdkProducts: [Product] = [%s]\nlet sdkDependencies: [Package.Dependency] = []\nlet sdkTargets: [Target] = [\n    %s,\n    .target(name: %q, %slinkerSettings: [%s])\n]\n",
		strings.Join(declared, ", "), binary, linkTarget, resourceSetting, strings.Join(settings, ", "))
}

// Slice assembles the macOS SDK package from build's objects, the public
// interfaces and the Skia prebuilt that task prebuilt produces.
func Slice(build framework.Build, name, prebuilt string) task.Task {
	products := sdk.Products(build.Graph, framework.MacOS)
	objects, interfaces := sdkarchive.Producers(build, products)
	sources := func(ctx context.Context, env *task.Env) (sdk.SourcePackage, error) {
		if err := notices.CheckSDK(env.Workspace, build.Graph, framework.MacOS, products); err != nil {
			return sdk.SourcePackage{}, err
		}
		return sdk.ResolveSourcePackage(ctx, env.Workspace, build.Graph, framework.MacOS, nil, []string{sdk.PackageFiles})
	}
	return task.Task{
		Name: name, Role: role.MacOS, Recipe: identity.Module + "/internal/applesdk", Tools: []string{"xcode"},
		Needs: append(sdkarchive.Union(objects, interfaces), prebuilt), Outputs: []string{"package", "assets", "section"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			source, err := sources(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			terms, err := identity.GitSources(ctx, env.Workspace, notices.Inputs(notices.SDK))
			if err != nil {
				return identity.Inputs{}, err
			}
			links, err := systemLinks(build.Graph, products, build.Platform())
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{}
			for slot, producers := range map[string][]string{"objects": objects, "interface": interfaces, "tree": {prebuilt}} {
				if err := framework.Consume(env, consumed, slot, producers...); err != nil {
					return identity.Inputs{}, err
				}
			}
			return identity.Inputs{
				Sources: append(source.Sources, terms...), Consumed: consumed,
				Arguments: []string{section(products, links, sdk.MacOS.Target, sdk.MacOS.LocalBinary())},
			}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			source, err := sources(ctx, env)
			if err != nil {
				return nil, err
			}
			links, err := systemLinks(build.Graph, products, build.Platform())
			if err != nil {
				return nil, err
			}
			pkg, assets := filepath.Join(directory, "package"), filepath.Join(directory, "assets")
			local := section(products, links, sdk.MacOS.Target, sdk.MacOS.LocalBinary())
			if err := source.Stage(pkg, []byte(sdk.Manifest([]sdk.Part{{OS: sdk.MacOS.OS, Section: local}}))); err != nil {
				return nil, err
			}
			if err := notices.Install(env.Workspace, pkg, notices.SDK); err != nil {
				return nil, err
			}
			bundle := filepath.Join(pkg, sdk.MacOS.Bundle)
			contents := filepath.Join(bundle, platform)
			if err := os.MkdirAll(contents, 0755); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(bundle, "Info.plist"), []byte(info), 0644); err != nil {
				return nil, err
			}
			if err := stage(ctx, env, name, directory, filepath.Join(contents, library), prebuilt, objects, interfaces, links, nil); err != nil {
				return nil, err
			}
			if err := os.Mkdir(assets, 0755); err != nil {
				return nil, err
			}
			asset := filepath.Join(assets, sdk.MacOS.Asset())
			if err := archive.WriteZip(bundle, asset); err != nil {
				return nil, err
			}
			checksum, err := sdkformat.SHA256File(asset)
			if err != nil {
				return nil, err
			}
			remote := filepath.Join(directory, "section")
			if err := os.WriteFile(remote, []byte(section(products, links, sdk.MacOS.Target, sdk.MacOS.RemoteBinary(checksum))), 0644); err != nil {
				return nil, err
			}
			return sdk.PackageOutputs(pkg, assets, remote)
		},
	}
}

func stage(ctx context.Context, env *task.Env, name, directory, output, prebuilt string, objects, interfaces, links []string, mobile *macroot.Mobile) error {
	for _, producer := range interfaces {
		if err := sdkarchive.PlaceInterface(ctx, env, producer, filepath.Join(directory, "interfaces", producer), filepath.Dir(output)); err != nil {
			return err
		}
	}
	held, err := sdkarchive.FrameworkObjects(ctx, env, objects, directory, readObject)
	if err != nil {
		return err
	}
	skia, err := env.Tree(ctx, prebuilt)
	if err != nil {
		return err
	}
	if mobile != nil {
		skia, err = arm64Archives(ctx, env, name, directory, skia)
		if err != nil {
			return err
		}
	}
	held, err = sdkarchive.WithSkia(held, skia, readObject)
	if err != nil {
		return err
	}
	return link(ctx, env, name, held, links, directory, output, mobile)
}

// Skia's iOS GN target produces universal arm64 + arm64e archives.
// Select the requested ABI before reading members or resolving symbols.
func arm64Archives(ctx context.Context, env *task.Env, name, dir, source string) (string, error) {
	xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
	if err != nil {
		return "", err
	}
	lipo, err := xcode.Tool("lipo")
	if err != nil {
		return "", err
	}
	root, vars, err := xcode.Action(dir)
	if err != nil {
		return "", err
	}
	root.Read(source)
	out := filepath.Join(dir, "skia")
	if err := os.MkdirAll(filepath.Join(out, "lib"), 0755); err != nil {
		return "", err
	}
	files, err := filepath.Glob(filepath.Join(source, "lib", "*.a"))
	if err != nil {
		return "", err
	}
	var actions []task.Action
	for _, path := range files {
		base := filepath.Base(path)
		args := []string{path, "-thin", "arm64", "-output", filepath.Join(out, "lib", base)}
		actions = append(actions, task.Action{Name: name + ".thin." + base, Command: process.Command{
			Path: lipo, Args: args, Dir: dir, Env: vars, Isolated: true, Root: root,
		}})
	}
	return out, env.Execute(ctx, actions)
}

// link writes the archive of objects under names an application's own code
// cannot share, and links all of it once with no symbol left over, so any
// part an application reaches resolves.
func link(ctx context.Context, env *task.Env, name string, objects []sdkarchive.Object, links []string, directory, output string, mobile *macroot.Mobile) error {
	staging := filepath.Join(directory, "members")
	if err := os.Mkdir(staging, 0755); err != nil {
		return err
	}
	renamed := map[string]string{}
	for _, symbol := range sdkarchive.SharedNames(objects) {
		renamed[symbol] = "bitmeadow_sdk_" + symbol
	}
	for i, o := range objects {
		data, err := rename(o.Data, renamed)
		if err != nil {
			return fmt.Errorf("%s: %w", o.Name, err)
		}
		objects[i].Data = data
	}
	members, err := sdkarchive.WriteMembers(objects, staging)
	if err != nil {
		return err
	}
	list := filepath.Join(staging, "members")
	if err := os.WriteFile(list, []byte(strings.Join(members, "\n")+"\n"), 0644); err != nil {
		return err
	}
	xcode, err := macroot.Role(env.Baseline.MacOS.Xcode)
	if err != nil {
		return err
	}
	target, swift := macroot.Target, "macosx"
	if mobile != nil {
		target, swift = mobile.Triple, strings.ToLower(mobile.SDK)
		xcode.SDK = mobile.Sysroot(xcode)
	}
	root, variables, err := xcode.Action(directory)
	if err != nil {
		return err
	}
	// Apple's archivers stamp member times unless ZERO_AR_DATE is set.
	variables = append(variables, "ZERO_AR_DATE=1")
	command := func(program string, args ...string) (process.Command, error) {
		path, err := xcode.Tool(program)
		return process.Command{Path: path, Args: args, Dir: staging, Env: variables, Isolated: true, Root: root}, err
	}
	merge, err := command("libtool", "-static", "-no_warning_for_no_symbols", "-o", output, "-filelist", list)
	if err != nil {
		return err
	}
	args := []string{
		"-target", target, "-isysroot", xcode.SDK, "-dynamiclib", "-o", filepath.Join(directory, "check.dylib"),
		"-L" + filepath.Join(xcode.Toolchain(), "lib", "swift", swift), "-L" + filepath.Join(xcode.SDK, "usr", "lib", "swift"),
		"-Wl,-force_load," + output,
	}
	for _, link := range links {
		args = append(args, strings.Split(link, " ")...)
	}
	check, err := command("clang++", args...)
	if err != nil {
		return err
	}
	return env.Execute(ctx, []task.Action{
		{Name: name + ".archive", Command: merge},
		{Name: name + ".check", After: []string{name + ".archive"}, Command: check},
	})
}
