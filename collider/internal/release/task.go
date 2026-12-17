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
	"github.com/nucleus-os/nucleus/collider/internal/docc"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/release"

// The release tree's entries beside the package.
const (
	PackageDirectory = "package"
	DocsAsset        = "docs.tar.gz"
	RecordFile       = "release.json"
)

// Record describes a release tree to the step that publishes it.
type Record struct {
	Repository             string   `json:"repository"`
	Assets                 []Asset  `json:"assets"`
	DocsVersionPlaceholder string   `json:"docsVersionPlaceholder"`
	PackageEntries         []string `json:"packageEntries"`
}

// Asset is a platform's binary download: the GitHub release that holds it,
// derived from its checksum, and the checksum SwiftPM verifies.
type Asset struct {
	Name     string `json:"name"`
	Tag      string `json:"tag"`
	Checksum string `json:"checksum"`
}

// A Slice names the task that assembles one platform's SDK package.
type Slice struct {
	Owner    string
	Task     string
	Platform sdk.Platform
}

func (slice Slice) check() string { return "sdk.release-check." + slice.Owner }

// Release joins the platforms' slices into a release tree: one package
// whose manifest gives each platform its own section, the union of the
// slices' sources, each platform's binary as a download, and the site when
// docs names the task that builds it. A tree of one platform is that
// platform's complete package: its manifest declares that platform alone,
// and it carries no site, which documents the SDK of every platform. It
// reads no tools. Slices that share a path must agree on its bytes.
func Release(name string, platforms []Slice, docs string) task.Task {
	var needs []string
	if docs != "" {
		needs = append(needs, docs)
	}
	for _, slice := range platforms {
		needs = append(needs, slice.Task, slice.check())
	}
	return task.Task{
		Name:    name,
		Needs:   needs,
		Recipe:  recipe,
		Outputs: []string{"release"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			var err error
			for _, slice := range platforms {
				if consumed[slice.Platform.Name+"-targets"], err = env.Digest(slice.check(), "targets"); err != nil {
					return identity.Inputs{}, err
				}
				for _, slot := range []string{"package", "assets", "section"} {
					if consumed[slice.Platform.Name+"-"+slot], err = env.Digest(slice.Task, slot); err != nil {
						return identity.Inputs{}, err
					}
				}
			}
			if docs != "" {
				if consumed["site"], err = env.Digest(docs, "site"); err != nil {
					return identity.Inputs{}, err
				}
			}
			return identity.Inputs{Arguments: []string{sdk.Repository}, Consumed: consumed}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			stage := filepath.Join(directory, "stage")
			pkg := filepath.Join(stage, PackageDirectory)
			if err := os.MkdirAll(pkg, 0755); err != nil {
				return nil, err
			}
			record := Record{Repository: sdk.Repository}
			var parts []sdk.Part
			for _, slice := range platforms {
				platform := slice.Platform
				tree, err := env.Fetch(ctx, slice.Task, "package")
				if err != nil {
					return nil, err
				}
				unpacked := filepath.Join(directory, platform.Name)
				if err := archive.Extract(tree, unpacked); err != nil {
					return nil, err
				}
				if err := merge(unpacked, pkg, platform.Bundle); err != nil {
					return nil, fmt.Errorf("join the %s slice: %w", platform.Name, err)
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
					asset := filepath.Join(unzip, filename)
					checksum, err := sdk.SHA256File(asset)
					if err != nil {
						return nil, err
					}
					target := platform
					if platform == sdk.MacOS {
						target.Bundle = strings.TrimSuffix(filename, ".zip")
						target.Target = strings.TrimSuffix(target.Bundle, ".xcframework")
					}
					if platform == sdk.Linux && filename == sdk.Slang.Asset() {
						target = sdk.Slang
					}
					if target.Asset() != filename || !strings.Contains(string(text), target.RemoteBinary(checksum)) {
						return nil, fmt.Errorf("unmatched SDK asset %s", filename)
					}
					if err := os.Rename(asset, filepath.Join(stage, filename)); err != nil {
						return nil, err
					}
					record.Assets = append(record.Assets, Asset{Name: filename, Tag: target.AssetTag(checksum), Checksum: checksum})
				}
				parts = append(parts, sdk.Part{OS: platform.OS, Section: string(text)})
			}
			if err := os.WriteFile(filepath.Join(pkg, "Package.swift"), []byte(sdk.Manifest(parts)), 0644); err != nil {
				return nil, err
			}
			if docs != "" {
				site, err := env.Fetch(ctx, docs, "site")
				if err != nil {
					return nil, err
				}
				if err := compress(site, filepath.Join(stage, DocsAsset)); err != nil {
					return nil, err
				}
				record.DocsVersionPlaceholder = docc.VersionPlaceholder
			}
			entries, err := os.ReadDir(pkg)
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
		},
	}
}

// merge copies a slice's package into the release package, leaving out its
// manifest and its in-place binary. A path already there must hold the same
// bytes and mode.
func merge(slice, pkg, bundle string) error {
	return filepath.WalkDir(slice, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		relative, err := filepath.Rel(slice, path)
		if err != nil || relative == "." {
			return err
		}
		if relative == "Package.swift" || relative == bundle || relative == sdk.Slang.Bundle || strings.HasSuffix(relative, ".xcframework") {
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
					return fmt.Errorf("the slices disagree on %s", relative)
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
				return fmt.Errorf("the slices disagree on %s", relative)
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
