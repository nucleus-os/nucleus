// Package windowssdk stages the Windows SDK with both Win32 graphics paths.
package windowssdk

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/notices"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkarchive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const library = "BitmeadowWindows"

// Swift Build discovers the .a and places the COFF library and ICU data
// from DebugSymbolsPath beside the consumer executable. On Windows it links
// the .a by its whole base name and lld-link adds .lib, so the .a has no lib
// prefix: its name must be the COFF library's.
const emptyArchive = "!<arch>\n"

const info = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>AvailableLibraries</key><array><dict>
<key>BinaryPath</key><string>` + library + `.a</string>
<key>DebugSymbolsPath</key><string>link</string>
<key>LibraryIdentifier</key><string>windows-x86_64</string>
<key>LibraryPath</key><string>` + library + `.a</string>
<key>SupportedArchitectures</key><array><string>x86_64</string></array>
<key>SupportedPlatform</key><string>windows</string>
</dict></array>
<key>CFBundlePackageType</key><string>XFWK</string>
<key>XCFrameworkFormatVersion</key><string>1.0</string>
</dict></plist>
`

// VulkanC autolinks vulkan.lib. Ship the lazy loader under that name so
// SwiftPM and the archive's default-library directives select the same code.
var systemLibraries = []string{"vulkan", "dwrite", "user32", "gdi32", "ole32", "advapi32", "delayimp"}

func section(products []string, binary string) string {
	var declared []string
	for _, product := range products {
		declared = append(declared, fmt.Sprintf(".library(name: %q, targets: [%q, \"BitmeadowLink\"])", product, library))
	}
	var settings []string
	for _, name := range systemLibraries {
		settings = append(settings, fmt.Sprintf(".linkedLibrary(%q)", name))
	}
	return fmt.Sprintf("let sdkProducts: [Product] = [%s]\nlet sdkDependencies: [Package.Dependency] = []\nlet sdkTargets: [Target] = [\n    %s,\n    .target(name: \"BitmeadowLink\", linkerSettings: [%s])\n]\n",
		strings.Join(declared, ", "), binary, strings.Join(settings, ", "))
}

// Slice assembles the Windows SDK package from build's objects, the public
// interfaces and the Skia prebuilt that task prebuilt produces.
func Slice(build framework.Build, name, prebuilt string) task.Task {
	products := sdk.Products(build.Graph, framework.Windows)
	objects, interfaces := sdkarchive.Producers(build, products)
	needs := sdkarchive.Union(objects, interfaces)
	local := section(products, sdk.Windows.LocalBinary())
	sources := func(ctx context.Context, env *task.Env) (sdk.SourcePackage, error) {
		if err := notices.CheckSDK(env.Workspace, build.Graph, framework.Windows, products); err != nil {
			return sdk.SourcePackage{}, err
		}
		return sdk.ResolveSourcePackage(ctx, env.Workspace, build.Graph, framework.Windows, nil, []string{sdk.PackageFiles})
	}
	t := task.Task{
		Name: name, Role: build.Role, Group: build.Configuration.Group, Configuration: build.Configuration.Name, Tools: build.RequiredTools(), Recipe: identity.Module + "/internal/windowssdk",
		Needs: append(needs, prebuilt), Outputs: []string{"package", "assets", "section"},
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
				"objects": objects, "interface": interfaces, "tree": {prebuilt},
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
			if err := source.Stage(pkg, []byte(sdk.Manifest([]sdk.Part{{OS: sdk.Windows.OS, Section: local}}))); err != nil {
				return nil, err
			}
			if err := notices.Install(env.Workspace, pkg, notices.SDK); err != nil {
				return nil, err
			}
			bundle := filepath.Join(pkg, sdk.Windows.Bundle)
			contents := filepath.Join(bundle, "windows-x86_64")
			if err := os.MkdirAll(filepath.Join(contents, "link"), 0755); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(bundle, "Info.plist"), []byte(info), 0644); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(contents, library+".a"), []byte(emptyArchive), 0644); err != nil {
				return nil, err
			}
			for _, producer := range interfaces {
				if err := sdkarchive.PlaceInterface(ctx, env, producer, filepath.Join(directory, "interfaces", producer), contents); err != nil {
					return nil, err
				}
			}
			if err := assemble(ctx, env, build, name, objects, directory, filepath.Join(contents, "link")); err != nil {
				return nil, err
			}

			if err := os.Mkdir(assets, 0755); err != nil {
				return nil, err
			}
			asset := filepath.Join(assets, sdk.Windows.Asset())
			if err := archive.WriteZip(bundle, asset); err != nil {
				return nil, err
			}
			checksum, err := sdkformat.SHA256File(asset)
			if err != nil {
				return nil, err
			}
			remote := filepath.Join(directory, "section")
			text := section(products, sdk.Windows.RemoteBinary(checksum))
			if err := os.WriteFile(remote, []byte(text), 0644); err != nil {
				return nil, err
			}
			return sdk.PackageOutputs(pkg, assets, remote)
		},
	}
	if build.Role == role.Linux {
		return linuxroot.Compile.Reads(t)
	}
	return t
}
