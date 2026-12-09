package sdkchain

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/execution"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
	"github.com/nucleus-os/nucleus/collider/internal/swiftmanifest"
)

const (
	linuxManifest = "swift-manifest.linux-x86_64"
	macOSManifest = "swift-manifest.macos-arm64"
	skiaBundle    = "sdk.skia-bundle.linux"
	export        = "sdk.export"
	check         = "sdk.check"
	skiaPrebuilt  = "skia.prebuilt.linux-x86_64"
)

// prebuiltPackages are the Linux packages the Skia prebuilt compile reads:
// the compiler, the archiver, and the system headers Skia includes.
var prebuiltPackages = []string{"clang-21", "libc6-dev", "libfontconfig1-dev", "libstdc++-15-dev", "llvm-21"}

const (
	prebuiltClang   = "clang-21"
	prebuiltClangxx = "clang++-21"
)

// skiaPackages are the Linux packages the Skia bundle actions read. The
// actions run the versioned executables these packages install.
var skiaPackages = []string{"clang-21", "libfontconfig1-dev", "llvm-21"}

const (
	skiaClang = "clang++-21"
	skiaAr    = "llvm-ar-21"
)

var catalog = []task{
	manifestTask(linuxManifest, role.Linux),
	manifestTask(macOSManifest, role.MacOS),
	{
		name: skiaPrebuilt,
		role: role.Linux,
		inputs: func(ctx context.Context, c *chain) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, c.Workspace, []string{
				skia.Gitlink,
				"collider/internal/acquire",
				"collider/internal/archive/tree.go",
				"collider/internal/skia",
			})
			if err != nil {
				return identity.Inputs{}, err
			}
			if _, err := skiaCommit(sources); err != nil {
				return identity.Inputs{}, err
			}
			tools := map[string]string{
				"go": c.baseline.Go, "system": c.baseline.Linux.System,
				"gn": skia.LinuxGN.SHA256, "ninja": skia.LinuxNinja.SHA256,
			}
			for _, name := range prebuiltPackages {
				if tools[name], err = c.baseline.Package(name); err != nil {
					return identity.Inputs{}, err
				}
			}
			arguments := append(skia.LinuxGNArguments(prebuiltClang, prebuiltClangxx, skiaAr, skia.KeySource, skia.KeyBuild), "--")
			arguments = append(append(arguments, skia.NinjaTargets...), "--")
			arguments = append(append(arguments, skia.LinuxDependencies...), "--")
			return identity.Inputs{
				Task:      skiaPrebuilt,
				Role:      role.Linux,
				Arguments: append(arguments, skia.LinuxArchives...),
				Outputs:   []string{"tree"},
				Sources:   sources,
				Tools:     tools,
			}, nil
		},
		check: func(ctx context.Context, c *chain) error {
			return c.baseline.Check(ctx, prebuiltPackages, false)
		},
		execute: func(ctx context.Context, c *chain, directory string) (map[string]string, error) {
			sources, err := identity.GitSources(ctx, c.Workspace, []string{skia.Gitlink})
			if err != nil {
				return nil, err
			}
			commit, err := skiaCommit(sources)
			if err != nil {
				return nil, err
			}
			source := filepath.Join(directory, "source")
			if err := skia.StageSource(ctx, commit, skia.LinuxDependencies, source); err != nil {
				return nil, fmt.Errorf("acquire Skia %s: %w", commit, err)
			}
			gn, ninja := filepath.Join(directory, "bin", "gn"), filepath.Join(directory, "bin", "ninja")
			if err := skia.LinuxGN.Install(ctx, gn); err != nil {
				return nil, fmt.Errorf("acquire GN: %w", err)
			}
			if err := skia.LinuxNinja.Install(ctx, ninja); err != nil {
				return nil, fmt.Errorf("acquire Ninja: %w", err)
			}
			tree := filepath.Join(directory, "tree")
			run, err := skia.Build(ctx, skia.BuildOptions{
				Workspace: c.Workspace, Source: source, Work: filepath.Join(directory, "work"),
				GN: gn, Ninja: ninja, Archives: skia.LinuxArchives, Output: tree,
				Arguments: func(source, build string) []string {
					return skia.LinuxGNArguments(prebuiltClang, prebuiltClangxx, skiaAr, source, build)
				},
				Report: execution.NewReport(c.Log, nil, os.Getenv("GITHUB_ACTIONS") == "true"),
			})
			if run != "" {
				fmt.Fprintln(c.Log, "Run:", run)
			}
			return map[string]string{"tree": tree}, err
		},
	},
	{
		name:  skiaBundle,
		role:  role.Linux,
		needs: []string{skiaPrebuilt},
		inputs: func(ctx context.Context, c *chain) (identity.Inputs, error) {
			swift, err := c.baseline.Swift(role.Linux)
			if err != nil {
				return identity.Inputs{}, err
			}
			tools := map[string]string{"go": c.baseline.Go, "system": c.baseline.Linux.System, "swift": swift}
			for executable, name := range map[string]string{skiaClang: "clang-21", skiaAr: "llvm-21", "fontconfig": "libfontconfig1-dev"} {
				if tools[executable], err = c.baseline.Package(name); err != nil {
					return identity.Inputs{}, err
				}
			}
			prebuilt, err := c.digest(skiaPrebuilt, "tree")
			if err != nil {
				return identity.Inputs{}, err
			}
			return sdk.LinuxSkiaKey(ctx, c.Workspace, prebuilt, tools)
		},
		check: func(ctx context.Context, c *chain) error {
			return c.baseline.Check(ctx, skiaPackages, false)
		},
		execute: func(ctx context.Context, c *chain, directory string) (map[string]string, error) {
			tree, err := c.fetch(ctx, skiaPrebuilt, "tree")
			if err != nil {
				return nil, err
			}
			prebuilt := filepath.Join(directory, "prebuilt")
			if err := archive.Extract(tree, prebuilt); err != nil {
				return nil, fmt.Errorf("unpack the Skia prebuilt: %w", err)
			}
			include, err := swiftInclude(c.Swift)
			if err != nil {
				return nil, err
			}
			zip := filepath.Join(directory, "zip")
			report := execution.NewReport(c.Log, nil, os.Getenv("GITHUB_ACTIONS") == "true")
			run, err := sdk.BuildLinuxSkia(ctx, c.Workspace, prebuilt, include, skiaClang, skiaAr, zip, report)
			if run != "" {
				fmt.Fprintln(c.Log, "Run:", run)
			}
			return map[string]string{"zip": zip}, err
		},
	},
	{
		name:  export,
		role:  role.MacOS,
		needs: []string{linuxManifest, macOSManifest, skiaBundle},
		inputs: func(ctx context.Context, c *chain) (identity.Inputs, error) {
			source, err := c.sourcePackage(ctx)
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := map[string]string{
				"macos-xcframework": "sha256:" + c.prereqs.SkiaXCFramework.SHA256,
			}
			for name, output := range map[string][2]string{
				"linux-manifest": {linuxManifest, "manifest"},
				"macos-manifest": {macOSManifest, "manifest"},
				"linux-skia-zip": {skiaBundle, "zip"},
			} {
				if consumed[name], err = c.digest(output[0], output[1]); err != nil {
					return identity.Inputs{}, err
				}
			}
			sources, err := identity.GitSources(ctx, c.Workspace, []string{"Package.resolved"})
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{
				Task:     export,
				Role:     role.MacOS,
				Outputs:  []string{"snapshot"},
				Sources:  append(sources, source.Sources...),
				Tools:    map[string]string{"go": c.baseline.Go, "system": c.baseline.MacOS.System},
				Consumed: consumed,
			}, nil
		},
		execute: func(ctx context.Context, c *chain, directory string) (map[string]string, error) {
			source, err := c.sourcePackage(ctx)
			if err != nil {
				return nil, err
			}
			sources := filepath.Join(directory, "sources")
			if err := source.Stage(sources); err != nil {
				return nil, err
			}
			archive := filepath.Join(directory, "NucleusSkia.xcframework.zip")
			framework := c.prereqs.SkiaXCFramework
			if err := product.Download(ctx, framework.URL, framework.SHA256, archive); err != nil {
				return nil, fmt.Errorf("acquire the Skia XCFramework: %w", err)
			}
			unpacked := filepath.Join(directory, "xcframework")
			if output, err := exec.CommandContext(ctx, "ditto", "-x", "-k", archive, unpacked).CombinedOutput(); err != nil {
				return nil, fmt.Errorf("unpack the Skia XCFramework: %w: %s", err, output)
			}
			zip, err := c.fetch(ctx, skiaBundle, "zip")
			if err != nil {
				return nil, err
			}
			snapshot := filepath.Join(directory, "snapshot")
			err = sdk.ExportSnapshot(ctx, sources, filepath.Join(unpacked, "NucleusSkia.xcframework"), zip, snapshot)
			return map[string]string{"snapshot": snapshot}, err
		},
	},
	{
		name:  check,
		role:  role.MacOS,
		needs: []string{export},
		inputs: func(ctx context.Context, c *chain) (identity.Inputs, error) {
			snapshot, err := c.digest(export, "snapshot")
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, c.Workspace, []string{"collider/internal/sdk/check.go"})
			if err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{
				Task:      check,
				Role:      role.MacOS,
				Arguments: c.checkPlatforms(),
				Outputs:   []string{"record"},
				Sources:   sources,
				Tools:     map[string]string{"go": c.baseline.Go},
				Consumed:  map[string]string{"snapshot": snapshot},
			}, nil
		},
		execute: func(ctx context.Context, c *chain, directory string) (map[string]string, error) {
			snapshot, err := c.fetch(ctx, export, "snapshot")
			if err != nil {
				return nil, err
			}
			record, err := sdk.CheckSnapshot(snapshot, c.checkPlatforms())
			if err != nil {
				return nil, err
			}
			path := filepath.Join(directory, "record")
			return map[string]string{"record": path}, os.WriteFile(path, record, 0644)
		},
	},
}

// skiaCommit reads the Skia commit the checkout pins. A prebuilt lookup needs
// only this gitlink, not the Skia checkout.
func skiaCommit(sources []identity.Source) (string, error) {
	for _, source := range sources {
		if source.Path == skia.Gitlink && source.Mode == "160000" {
			return source.Object, nil
		}
	}
	return "", fmt.Errorf("%s is not a pinned gitlink", skia.Gitlink)
}

func manifestTask(name, owner string) task {
	return task{
		name: name,
		role: owner,
		inputs: func(ctx context.Context, c *chain) (identity.Inputs, error) {
			swift, err := c.baseline.Swift(owner)
			if err != nil {
				return identity.Inputs{}, err
			}
			inputs, err := swiftmanifest.Inputs(ctx, c.Workspace, ".", owner, map[string]string{"go": c.baseline.Go, "swift": swift})
			inputs.Task = name
			return inputs, err
		},
		check: func(ctx context.Context, c *chain) error {
			return c.baseline.Check(ctx, nil, owner == role.MacOS)
		},
		execute: func(ctx context.Context, c *chain, directory string) (map[string]string, error) {
			path := filepath.Join(directory, "manifest")
			file, err := os.Create(path)
			if err != nil {
				return nil, err
			}
			defer file.Close()
			if err := swiftmanifest.Dump(ctx, c.Workspace, ".", c.Swift, file); err != nil {
				return nil, err
			}
			return map[string]string{"manifest": path}, file.Close()
		},
	}
}

func (c *chain) checkPlatforms() []string {
	if len(c.CheckPlatforms) == 0 {
		return sdk.CheckPlatforms
	}
	platforms := slices.Clone(c.CheckPlatforms)
	slices.Sort(platforms)
	return slices.Compact(platforms)
}

func (c *chain) sourcePackage(ctx context.Context) (sdk.SourcePackage, error) {
	var manifests [2][]byte
	for i, task := range []string{macOSManifest, linuxManifest} {
		path, err := c.fetch(ctx, task, "manifest")
		if err != nil {
			return sdk.SourcePackage{}, err
		}
		if manifests[i], err = os.ReadFile(path); err != nil {
			return sdk.SourcePackage{}, err
		}
	}
	return sdk.ResolveSourcePackage(ctx, c.Workspace, manifests[0], manifests[1])
}

func swiftInclude(swift string) (string, error) {
	executable, err := exec.LookPath(swift)
	if err != nil {
		return "", err
	}
	executable, err = filepath.EvalSymlinks(executable)
	if err != nil {
		return "", err
	}
	include := filepath.Join(filepath.Dir(filepath.Dir(executable)), "include")
	if _, err := os.Stat(filepath.Join(include, "swift")); err != nil {
		return "", fmt.Errorf("the Swift toolchain at %s lacks its C++ interop headers: %w", executable, err)
	}
	return include, nil
}
