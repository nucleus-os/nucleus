package release

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdklayout"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Unified joins platforms' packages into the release one version carries:
// one package whose manifest gives each platform SwiftPM builds for its own
// section, the union of the packages' sources and descriptors, every
// platform's binary as the download its package already names, and the site
// docs builds. It reads the packages as each platform assembled them and
// nothing they were made from, so the version holds exactly those bytes: it
// builds no framework and reads no tools. Packages that share a path must
// agree on its bytes, and no two may declare one platform. The record names
// each platform of without, which no package may be for.
func Unified(name string, packages []string, docs string, without []sdkformat.Omission) task.Task {
	return task.Task{
		Name:    name,
		Needs:   append(slices.Clone(packages), docs),
		Recipe:  recipe,
		Outputs: []string{"release"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			var err error
			for _, member := range packages {
				if consumed[member], err = env.Digest(member, "release"); err != nil {
					return identity.Inputs{}, err
				}
			}
			if consumed["site"], err = env.Digest(docs, "site"); err != nil {
				return identity.Inputs{}, err
			}
			arguments := []string{sdkformat.Repository}
			for _, omission := range without {
				arguments = append(arguments, "without", omission.Platform, omission.Reason, omission.Newest)
			}
			return identity.Inputs{Arguments: arguments, Consumed: consumed}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			stage := filepath.Join(directory, "stage")
			if err := os.MkdirAll(filepath.Join(stage, sdkformat.PackageDirectory), 0755); err != nil {
				return nil, err
			}
			record := sdkformat.Record{Repository: sdkformat.Repository, VersionPlaceholder: sdklayout.VersionPlaceholder, Without: without}
			var parts []sdk.Part
			for _, member := range packages {
				tree, err := env.Fetch(ctx, member, "release")
				if err != nil {
					return nil, err
				}
				unpacked := filepath.Join(directory, member)
				if err := archive.Extract(tree, unpacked); err != nil {
					return nil, err
				}
				if parts, err = join(unpacked, stage, &record, parts); err != nil {
					return nil, fmt.Errorf("join %s: %w", member, err)
				}
			}
			var left []sdk.LeftOut
			for _, omission := range without {
				for _, platform := range []sdk.Platform{sdk.MacOS, sdk.Linux, sdk.Windows} {
					if platform.OS == omission.Platform {
						left = append(left, sdk.LeftOut{OS: platform.OS, Newest: omission.Newest})
					}
				}
			}
			manifest := filepath.Join(stage, sdkformat.PackageDirectory, "Package.swift")
			if err := os.WriteFile(manifest, []byte(sdk.Manifest(parts, left...)), 0644); err != nil {
				return nil, err
			}
			site, err := env.Fetch(ctx, docs, "site")
			if err != nil {
				return nil, err
			}
			if err := compress(site, filepath.Join(stage, DocsAsset)); err != nil {
				return nil, err
			}
			return seal(stage, record, directory)
		},
	}
}

// join adds one platform's unpacked package to the staged release: its
// sources, its downloads and their records. It returns parts with the
// platform's manifest section, if SwiftPM builds for the platform. No
// package joined before may be for the same platform. The package is taken
// as its own record describes it: every download must be the bytes the
// record names and one the section or a descriptor declares, and the
// package may carry nothing its record leaves out.
func join(unpacked, stage string, record *sdkformat.Record, parts []sdk.Part) ([]sdk.Part, error) {
	data, err := os.ReadFile(filepath.Join(unpacked, sdkformat.RecordFile))
	if err != nil {
		return nil, err
	}
	var member sdkformat.Record
	if err := json.Unmarshal(data, &member); err != nil {
		return nil, fmt.Errorf("read its record: %w", err)
	}
	if member.Repository != record.Repository {
		return nil, fmt.Errorf("it is published in %s, not %s", member.Repository, record.Repository)
	}
	if len(member.Assets) == 0 {
		return nil, errors.New("its record names no download")
	}
	platform := member.Assets[0].Platform
	if platform == "" || slices.ContainsFunc(member.Assets, func(asset sdkformat.Asset) bool { return asset.Platform != platform }) {
		return nil, errors.New("its record does not name one platform")
	}
	if slices.ContainsFunc(record.Assets, func(joined sdkformat.Asset) bool { return joined.Platform == platform }) {
		return nil, fmt.Errorf("another package already declares %s", platform)
	}
	if slices.ContainsFunc(record.Without, func(omission sdkformat.Omission) bool { return omission.Platform == platform }) {
		return nil, fmt.Errorf("the release leaves %s out", platform)
	}
	var part sdk.Part
	manifest, err := os.ReadFile(filepath.Join(unpacked, sdkformat.PackageDirectory, "Package.swift"))
	switch {
	case errors.Is(err, fs.ErrNotExist):
		for _, asset := range member.Assets {
			if asset.Descriptor == "" || !slices.Contains(member.PackageEntries, asset.Descriptor) {
				return nil, fmt.Errorf("neither a manifest nor a descriptor declares %s", asset.Name)
			}
		}
	case err != nil:
		return nil, err
	default:
		if part, err = section(string(manifest)); err != nil {
			return nil, err
		}
		if part.OS != platform {
			return nil, fmt.Errorf("its manifest is for %s and its record for %s", part.OS, platform)
		}
		if len(member.Assets) != strings.Count(part.Section, ".binaryTarget(") {
			return nil, fmt.Errorf("its record names %d downloads, which differs from its manifest", len(member.Assets))
		}
		parts = append(parts, part)
	}
	for _, name := range member.PackageEntries {
		if _, err := os.Lstat(filepath.Join(unpacked, sdkformat.PackageDirectory, name)); err != nil {
			return nil, fmt.Errorf("it lost %s, which its record names", name)
		}
	}
	entries, err := os.ReadDir(unpacked)
	if err != nil {
		return nil, err
	}
	for _, entry := range entries {
		name := entry.Name()
		if name != sdkformat.PackageDirectory && name != sdkformat.RecordFile && name != SymbolsDirectory && !slices.ContainsFunc(member.Assets, func(asset sdkformat.Asset) bool { return asset.Name == name }) {
			return nil, fmt.Errorf("it carries %s, which its record does not name", name)
		}
	}
	if err := merge(filepath.Join(unpacked, sdkformat.PackageDirectory), filepath.Join(stage, sdkformat.PackageDirectory), func(string) bool { return false }); err != nil {
		return nil, err
	}
	for _, asset := range member.Assets {
		if asset.Name != filepath.Base(asset.Name) || asset.Name == sdkformat.PackageDirectory || asset.Name == sdkformat.RecordFile || asset.Name == SymbolsDirectory || asset.Name == DocsAsset {
			return nil, fmt.Errorf("its record names the download %q", asset.Name)
		}
		file := filepath.Join(unpacked, asset.Name)
		checksum, err := sdkformat.SHA256File(file)
		if err != nil {
			return nil, err
		}
		if checksum != asset.Checksum {
			return nil, fmt.Errorf("%s is not the download its record names", asset.Name)
		}
		// SwiftPM downloads what the manifest names, and the publisher
		// uploads what the record names: both must be this file.
		if part.OS != "" && !strings.Contains(part.Section, "url: "+strconv.Quote(sdkformat.DownloadURL(asset.Name))+", checksum: "+strconv.Quote(asset.Checksum)+")") {
			return nil, fmt.Errorf("its manifest does not download %s from the version's release", asset.Name)
		}
		// One release holds every download beside the others.
		if slices.ContainsFunc(record.Assets, func(joined sdkformat.Asset) bool { return joined.Name == asset.Name }) {
			return nil, fmt.Errorf("another package already carries the download %s", asset.Name)
		}
		if err := os.Rename(file, filepath.Join(stage, asset.Name)); err != nil {
			return nil, err
		}
		record.Assets = append(record.Assets, asset)
	}
	return parts, nil
}

// section reads back the one platform section of a platform package's
// manifest. Writing that section again must give the same bytes, so a
// manifest of any other shape, or one that declares several platforms, is
// refused rather than read loosely.
func section(manifest string) (sdk.Part, error) {
	_, rest, opened := strings.Cut(manifest, "#if os(")
	system, rest, named := strings.Cut(rest, ")\n")
	text, _, closed := strings.Cut(rest, "#else\n#error(")
	part := sdk.Part{OS: system, Section: text}
	if !opened || !named || !closed || sdk.Manifest([]sdk.Part{part}) != manifest {
		return sdk.Part{}, fmt.Errorf("its manifest is not one platform's section as the SDK writes it")
	}
	return part, nil
}
