// Package applesdk stages the binary macOS SDK.
package applesdk

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/notices"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Each SwiftPM product must list its complete link closure. Binary targets
// cannot declare dependencies of their own. Shared C++ units appear once.
type applePackage struct {
	products []string
	units    []string
	public   map[string]bool
	targets  map[string][]string
}

func appleClosure(build framework.Build) applePackage {
	p := applePackage{products: sdk.Products(build.Graph, framework.MacOS), public: map[string]bool{}, targets: map[string][]string{}}
	for _, root := range p.products {
		units := append(build.RuntimeLibraries([]string{root}), root)
		p.targets[root] = units
		for _, u := range units {
			if !slices.Contains(p.units, u) {
				p.units = append(p.units, u)
				p.public[u] = build.Graph.Declared(u) && build.Graph.Module(u).Public
			}
		}
	}
	return p
}

// section declares the package's binaries: in place without checksums, and
// otherwise as the downloads whose checksums these are, by file name.
func (p applePackage) section(checksums map[string]string) string {
	tag := sdk.MacOS.AssetTag(checksums)
	var products, targets []string
	for _, root := range p.products {
		products = append(products, fmt.Sprintf(".library(name: %q, targets: [%s])", root, sdk.QuotedList(p.targets[root])))
	}
	for _, u := range p.units {
		target := sdk.MacOS
		target.Target = u
		target.Bundle = u + ".xcframework"
		if checksums == nil {
			targets = append(targets, target.LocalBinary())
		} else {
			targets = append(targets, target.RemoteBinary(tag, checksums[target.Asset()]))
		}
	}
	return fmt.Sprintf("let sdkProducts: [Product] = [%s]\nlet sdkDependencies: [Package.Dependency] = []\nlet sdkTargets: [Target] = [\n    %s\n]\n", strings.Join(products, ", "), strings.Join(targets, ",\n    "))
}

// Slice packages only linked code and reviewed public interfaces.
// The source snapshot used to generate documentation stays out of the SDK.
func Slice(build framework.Build, name string) task.Task {
	p := appleClosure(build)
	var links, interfaces []string
	for _, u := range p.units {
		links = append(links, build.LinkTask(u))
		if p.public[u] {
			interfaces = append(interfaces, build.CompileTask(u))
		}
	}
	sources := func(ctx context.Context, env *task.Env) (sdk.SourcePackage, error) {
		if err := notices.CheckSDK(env.Workspace, build.Graph, framework.MacOS, p.products); err != nil {
			return sdk.SourcePackage{}, err
		}
		return sdk.ResolveSourcePackage(ctx, env.Workspace, build.Graph, framework.MacOS, nil, []string{sdk.PackageFiles})
	}
	return task.Task{Name: name, Recipe: identity.Module + "/internal/applesdk", Needs: slices.Concat(links, interfaces), Outputs: []string{"package", "assets", "section"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			src, err := sources(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			terms, err := identity.GitSources(ctx, env.Workspace, notices.Inputs(notices.SDK))
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{}
			if err := framework.Consume(env, consumed, "tree", links...); err != nil {
				return identity.Inputs{}, err
			}
			if err := framework.Consume(env, consumed, "interface", interfaces...); err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{Sources: append(src.Sources, terms...), Consumed: consumed, Arguments: []string{p.section(nil)}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			source, err := sources(ctx, env)
			if err != nil {
				return nil, err
			}
			pkg, assets := filepath.Join(dir, "package"), filepath.Join(dir, "assets")
			if err := source.Stage(pkg, []byte(sdk.Manifest([]sdk.Part{{OS: sdk.MacOS.OS, Section: p.section(nil)}}))); err != nil {
				return nil, err
			}
			if err := notices.Install(env.Workspace, pkg, notices.SDK); err != nil {
				return nil, err
			}
			if err := os.Mkdir(assets, 0755); err != nil {
				return nil, err
			}
			sums := map[string]string{}
			for _, u := range p.units {
				tree, err := env.Tree(ctx, build.LinkTask(u))
				if err != nil {
					return nil, err
				}
				var api string
				if p.public[u] {
					input, err := env.Fetch(ctx, build.CompileTask(u), "interface")
					if err != nil {
						return nil, err
					}
					path := filepath.Join(dir, "interface-"+u)
					if err := archive.Extract(input, path); err != nil {
						return nil, err
					}
					api = filepath.Join(path, u+".swiftinterface")
				}
				bundle := u + ".xcframework"
				if err := stageFramework(pkg, u, tree, api); err != nil {
					return nil, fmt.Errorf("%s: %w", u, err)
				}
				zip := filepath.Join(assets, bundle+".zip")
				if err := archive.WriteZip(filepath.Join(pkg, bundle), zip); err != nil {
					return nil, err
				}
				sums[filepath.Base(zip)], err = sdk.SHA256File(zip)
				if err != nil {
					return nil, err
				}
			}
			section := filepath.Join(dir, "section")
			if err := os.WriteFile(section, []byte(p.section(sums)), 0644); err != nil {
				return nil, err
			}
			return sdk.PackageOutputs(pkg, assets, section)
		}}
}

const plistHeader = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>`

func stageFramework(pkg, unit, tree, api string) error {
	xc := filepath.Join(pkg, unit+".xcframework")
	slice := filepath.Join(xc, "macos-arm64")
	fw := filepath.Join(slice, unit+".framework")
	if err := os.MkdirAll(fw, 0755); err != nil {
		return err
	}
	binary := filepath.Join(fw, unit)
	lib := "lib" + unit + ".dylib"
	if err := sdk.CopyFile(filepath.Join(tree, "lib", lib), binary); err != nil {
		return err
	}
	if err := os.Chmod(binary, 0755); err != nil {
		return err
	}
	symbols := unit + ".framework.dSYM"
	dest := filepath.Join(slice, "dSYMs", symbols)
	if err := os.CopyFS(dest, os.DirFS(filepath.Join(tree, symbols))); err != nil {
		return err
	}
	dwarf := filepath.Join(dest, "Contents", "Resources", "DWARF")
	if err := os.Rename(filepath.Join(dwarf, lib), filepath.Join(dwarf, unit)); err != nil {
		return err
	}
	if api != "" {
		module := filepath.Join(fw, "Modules", unit+".swiftmodule")
		if err := os.MkdirAll(module, 0755); err != nil {
			return err
		}
		if err := sdk.CopyFile(api, filepath.Join(module, "arm64-apple-macos.swiftinterface")); err != nil {
			return err
		}
	}
	info := fmt.Sprintf(plistHeader+`
<key>CFBundleExecutable</key><string>%s</string>
<key>CFBundleIdentifier</key><string>org.nucleus-os.%s</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>27.0</string>
</dict></plist>`, unit, strings.ReplaceAll(unit, "_", "-"))
	if err := os.WriteFile(filepath.Join(fw, "Info.plist"), []byte(info), 0644); err != nil {
		return err
	}
	metadata := fmt.Sprintf(plistHeader+`
<key>CFBundlePackageType</key><string>XFWK</string>
<key>XCFrameworkFormatVersion</key><string>1.0</string>
<key>AvailableLibraries</key><array><dict>
<key>LibraryIdentifier</key><string>macos-arm64</string>
<key>LibraryPath</key><string>%[1]s.framework</string>
<key>BinaryPath</key><string>%[1]s.framework/%[1]s</string>
<key>DebugSymbolsPath</key><string>dSYMs</string>
<key>SupportedArchitectures</key><array><string>arm64</string></array>
<key>SupportedPlatform</key><string>macos</string>
</dict></array></dict></plist>`, unit)
	return os.WriteFile(filepath.Join(xc, "Info.plist"), []byte(metadata), 0644)
}
