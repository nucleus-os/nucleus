package wayland

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/hostswift"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/packageinput"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Generator is the generator's own package: its manifest, sources, and
// tests.
const Generator = "bindings/wayland/generator"

const syntax = "package.swift-syntax"

// Syntax acquires swift-syntax 604.0.0, the generator's one dependency.
func Syntax() task.Task {
	return packageinput.Source(syntax, "https://github.com/swiftlang/swift-syntax.git",
		"050f1a346fbbac0ca2cfb15a95274f7bd1cf0ccf")
}

// generatorPackage is the generator's package staged beside its dependency,
// which its manifest names there, so SwiftPM resolves nothing and builds
// without the network.
type generatorPackage struct{ root, manifest string }

// stageGenerator lays the package out in mutable state of this checkout,
// which the generation and the package's tests share. It rewrites only what
// changed, so SwiftPM rebuilds only that.
func stageGenerator(ctx context.Context, env *task.Env) (generatorPackage, error) {
	root := filepath.Join(env.Workspace, ".bitmeadow", "swiftpm", "wayland-generator")
	staged := generatorPackage{root: root, manifest: filepath.Join(root, "generator")}
	sources, err := identity.GitSources(ctx, env.Workspace, []string{Generator})
	if err != nil {
		return staged, err
	}
	if err := swiftpmstage.OpenScratch(root); err != nil {
		return staged, err
	}
	kept := map[string]bool{}
	for _, source := range sources {
		data, err := os.ReadFile(filepath.Join(env.Workspace, source.Path))
		if err != nil {
			return staged, err
		}
		target := filepath.Join(staged.manifest, strings.TrimPrefix(source.Path, Generator+"/"))
		kept[target] = true
		if held, err := os.ReadFile(target); err == nil && bytes.Equal(held, data) {
			continue
		}
		if err := os.MkdirAll(filepath.Dir(target), 0755); err != nil {
			return staged, err
		}
		if err := os.WriteFile(target, data, 0644); err != nil {
			return staged, err
		}
	}
	err = filepath.WalkDir(staged.manifest, func(path string, entry os.DirEntry, err error) error {
		if err != nil || entry.IsDir() || kept[path] {
			return err
		}
		return os.Remove(path)
	})
	if err != nil {
		return staged, err
	}
	tree, err := env.Tree(ctx, syntax)
	if err != nil {
		return staged, err
	}
	link := filepath.Join(root, "swift-syntax")
	if held, err := os.Readlink(link); err == nil && held == tree {
		return staged, nil
	}
	if err := os.RemoveAll(link); err != nil {
		return staged, err
	}
	return staged, os.Symlink(tree, link)
}

// swift is a SwiftPM command over the package. SwiftPM's own sandbox cannot
// be applied inside the root's. Its native build system lays products out
// alike on both hosts and gives the linker the root's temporary directory.
func (staged generatorPackage) swift(toolchain *hostswift.Toolchain, verb string, args ...string) (process.Command, error) {
	return toolchain.Command(staged.manifest, "swift", append([]string{verb, "--disable-sandbox", "--build-system", "native",
		"--package-path", staged.manifest, "--scratch-path", filepath.Join(staged.root, "build")}, args...)...)
}

// program is the generator SwiftPM builds, in the configuration its tests
// share.
func (staged generatorPackage) program() string {
	return filepath.Join(staged.root, "build", "debug", "SwiftWaylandGen")
}

// scannerActions compile wayland-scanner from the pinned release into
// directory: one C program over expat, which each host's system supplies.
func scannerActions(ctx context.Context, name, directory string, toolchain *hostswift.Toolchain) (string, []task.Action, error) {
	release := filepath.Join(directory, "wayland-"+currentVersion)
	download := release + ".tar.xz"
	if err := acquire.Download(ctx, releaseURL(currentVersion), currentSHA256, download); err != nil {
		return "", nil, err
	}
	// The release's build writes the version into this header. The scanner
	// reads its version from no other place.
	version := filepath.Join(directory, "scanner-include")
	if err := os.Mkdir(version, 0755); err != nil {
		return "", nil, err
	}
	header := fmt.Sprintf("#define WAYLAND_VERSION \"%s\"\n", currentVersion)
	if err := os.WriteFile(filepath.Join(version, "wayland-version.h"), []byte(header), 0644); err != nil {
		return "", nil, err
	}
	scanner := filepath.Join(directory, "wayland-scanner")
	compile, err := toolchain.Command(directory, "clang", "-O2", "-DHAVE_STRNDUP", "-I", version, "-I", filepath.Join(release, "src"),
		filepath.Join(release, "src", "scanner.c"), filepath.Join(release, "src", "wayland-util.c"), "-lexpat", "-o", scanner)
	return scanner, []task.Action{
		{Name: name + ".scanner-sources", Command: toolchain.Run(directory, "/usr/bin/tar", "-xJf", download)},
		{Name: name + ".scanner-compile", After: []string{name + ".scanner-sources"}, Command: compile},
	}, err
}
