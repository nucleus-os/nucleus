// Package release assembles the published form of the SDK: the package
// tree its repository carries, each platform's binary download, and the
// documentation site.
package release

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/release"

// The release tree's entries beside the package.
const (
	PackageDirectory = "package"
	DocsAsset        = "docs.tar.gz"
	RecordFile       = "release.json"
	// SymbolsDirectory holds what a platform's package documents, from
	// which the site is rendered. A version does not carry it.
	SymbolsDirectory = "symbols"
)

// Record describes a release tree to the step that publishes it. The
// manifest and the site's pages hold VersionPlaceholder where the version
// belongs.
type Record struct {
	Repository         string   `json:"repository"`
	Assets             []Asset  `json:"assets"`
	VersionPlaceholder string   `json:"versionPlaceholder"`
	PackageEntries     []string `json:"packageEntries"`
	// Without are the supported platforms the release leaves out.
	Without []Omission `json:"without,omitempty"`
}

// An Omission is a platform the SDK supports and a version does not carry,
// and why, as the version's notes tell it.
type Omission struct {
	Platform string `json:"platform"`
	Reason   string `json:"reason"`
	// Newest is the newest version that carries the platform, and empty
	// when none does.
	Newest string `json:"newest,omitempty"`
}

// Asset is one of a platform's binary downloads, which the version's GitHub
// release carries, and the checksum whoever downloads it verifies.
type Asset struct {
	Name     string `json:"name"`
	Checksum string `json:"checksum"`
	// Platform is the platform it is for, as os() names one SwiftPM
	// downloads for.
	Platform string `json:"platform"`
	// Descriptor is the package's file that binds a download the Nucleus
	// CLI installs to the SDK's commit. SwiftPM's have none: the manifest
	// names them.
	Descriptor string `json:"descriptor,omitempty"`
}

// A Slice names the task that assembles one platform's SDK package.
type Slice struct {
	Owner    string
	Task     string
	Platform sdk.Platform
}

func (slice Slice) check() string { return CheckTask(slice.Owner) }

// CheckTask names the task that builds a role's SDK slice and compares its
// interfaces with the role's baselines.
func CheckTask(role string) string { return "sdk.release-check." + role }

// Package assembles one platform's complete SDK package from its slice: a
// release tree whose manifest declares that platform alone, the slice's
// sources, the interfaces report measured of the platform's build, and the
// platform's binary as a download. Beside the package it holds what symbols
// extracted of the platform's documentation, from which a version's site is
// rendered. It reads no tools.
func Package(name string, slice Slice, report, symbols string) task.Task {
	platform := slice.Platform
	return task.Task{
		Name:    name,
		Needs:   []string{slice.Task, slice.check(), report, symbols},
		Recipe:  recipe,
		Outputs: []string{"release"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			var err error
			if consumed[platform.Name+"-targets"], err = env.Digest(slice.check(), "targets"); err != nil {
				return identity.Inputs{}, err
			}
			for _, slot := range []string{"package", "assets", "section"} {
				if consumed[platform.Name+"-"+slot], err = env.Digest(slice.Task, slot); err != nil {
					return identity.Inputs{}, err
				}
			}
			for _, mode := range contracts {
				if consumed[platform.Name+"-"+mode], err = env.Digest(report, mode); err != nil {
					return identity.Inputs{}, err
				}
			}
			if consumed[platform.Name+"-symbols"], err = env.Digest(symbols, "symbols"); err != nil {
				return identity.Inputs{}, err
			}
			return identity.Inputs{Arguments: []string{sdk.Repository}, Consumed: consumed}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			stage := filepath.Join(directory, "stage")
			pkg := filepath.Join(stage, PackageDirectory)
			if err := os.MkdirAll(pkg, 0755); err != nil {
				return nil, err
			}
			record := Record{Repository: sdk.Repository, VersionPlaceholder: sdklayout.VersionPlaceholder}
			tree, err := env.Fetch(ctx, slice.Task, "package")
			if err != nil {
				return nil, err
			}
			unpacked := filepath.Join(directory, platform.Name)
			if err := archive.Extract(tree, unpacked); err != nil {
				return nil, err
			}
			// The slice holds its binary in place for a local consumer.
			inPlace := func(relative string) bool {
				return relative == sdk.Slang.Bundle || strings.HasSuffix(relative, ".xcframework")
			}
			if err := merge(unpacked, pkg, inPlace); err != nil {
				return nil, fmt.Errorf("stage the %s slice: %w", platform.Name, err)
			}
			if err := os.Mkdir(filepath.Join(pkg, "abi"), 0755); err != nil {
				return nil, err
			}
			for _, mode := range contracts {
				measured, err := env.Fetch(ctx, report, mode)
				if err != nil {
					return nil, err
				}
				if err := compress(measured, filepath.Join(pkg, "abi", ContractFile(slice.Owner, mode))); err != nil {
					return nil, err
				}
			}
			extracted, err := env.Fetch(ctx, symbols, "symbols")
			if err != nil {
				return nil, err
			}
			if err := archive.Extract(extracted, filepath.Join(stage, SymbolsDirectory)); err != nil {
				return nil, err
			}
			assets, err := env.Fetch(ctx, slice.Task, "assets")
			if err != nil {
				return nil, err
			}
			section, err := env.Fetch(ctx, slice.Task, "section")
			if err != nil {
				return nil, err
			}
			text, err := os.ReadFile(section)
			if err != nil {
				return nil, err
			}
			unzip := filepath.Join(directory, platform.Name+"-downloads")
			if err := archive.Extract(assets, unzip); err != nil {
				return nil, err
			}
			entries, err := os.ReadDir(unzip)
			if err != nil {
				return nil, err
			}
			if len(entries) == 0 || len(entries) != strings.Count(string(text), ".binaryTarget(") {
				return nil, fmt.Errorf("%s binary count differs from manifest", platform.Name)
			}
			for _, entry := range entries {
				filename := entry.Name()
				checksum, err := sdk.SHA256File(filepath.Join(unzip, filename))
				if err != nil {
					return nil, err
				}
				target := platform
				if platform == sdk.Linux && filename == sdk.Slang.Asset() {
					target = sdk.Slang
				}
				if target.Asset() != filename || !strings.Contains(string(text), target.RemoteBinary(checksum)) {
					return nil, fmt.Errorf("unmatched SDK asset %s", filename)
				}
				if err := os.Rename(filepath.Join(unzip, filename), filepath.Join(stage, filename)); err != nil {
					return nil, err
				}
				record.Assets = append(record.Assets, Asset{Name: filename, Checksum: checksum, Platform: platform.OS})
			}
			manifest := sdk.Manifest([]sdk.Part{{OS: platform.OS, Section: string(text)}})
			if err := os.WriteFile(filepath.Join(pkg, "Package.swift"), []byte(manifest), 0644); err != nil {
				return nil, err
			}
			return seal(stage, record, directory)
		},
	}
}

// seal lists the staged package's entries in the record, writes the record
// beside the package and archives the release tree.
func seal(stage string, record Record, directory string) (map[string]string, error) {
	entries, err := os.ReadDir(filepath.Join(stage, PackageDirectory))
	if err != nil {
		return nil, err
	}
	for _, entry := range entries {
		record.PackageEntries = append(record.PackageEntries, entry.Name())
	}
	slices.Sort(record.PackageEntries)
	data, err := json.MarshalIndent(record, "", "  ")
	if err != nil {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(stage, RecordFile), append(data, '\n'), 0644); err != nil {
		return nil, err
	}
	output := filepath.Join(directory, "release.tar")
	return map[string]string{"release": output}, archive.Write(stage, output)
}

// merge copies a package tree into the release package, leaving out its
// manifest and what skip names. A path already there must hold the same
// bytes and mode.
func merge(from, pkg string, skip func(relative string) bool) error {
	return filepath.WalkDir(from, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		relative, err := filepath.Rel(from, path)
		if err != nil || relative == "." {
			return err
		}
		if relative == "Package.swift" || skip(relative) {
			if entry.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		target := filepath.Join(pkg, relative)
		info, err := entry.Info()
		if err != nil {
			return err
		}
		switch {
		case entry.IsDir():
			return os.MkdirAll(target, 0755)
		case info.Mode()&fs.ModeSymlink != 0:
			link, err := os.Readlink(path)
			if err != nil {
				return err
			}
			if existing, err := os.Readlink(target); err == nil {
				if existing != link {
					return fmt.Errorf("the packages disagree on %s", relative)
				}
				return nil
			}
			return os.Symlink(link, target)
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if existing, err := os.Lstat(target); err == nil {
			current, readErr := os.ReadFile(target)
			if readErr != nil || !bytes.Equal(current, data) || existing.Mode() != info.Mode() {
				return fmt.Errorf("the packages disagree on %s", relative)
			}
			return nil
		}
		return os.WriteFile(target, data, info.Mode().Perm())
	})
}

// compress gzips a file with an empty header, so the output depends only on
// the input bytes.
func compress(input, output string) error {
	source, err := os.Open(input)
	if err != nil {
		return err
	}
	defer source.Close()
	destination, err := os.Create(output)
	if err != nil {
		return err
	}
	writer, err := gzip.NewWriterLevel(destination, gzip.BestCompression)
	if err != nil {
		return errors.Join(err, destination.Close())
	}
	_, err = io.Copy(writer, source)
	return errors.Join(err, writer.Close(), destination.Close())
}
