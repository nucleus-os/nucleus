package release

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/docc"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Unified joins the platforms' packages into the release one version
// carries for every platform: one package whose manifest gives each
// platform its own section, the union of the packages' sources, every
// platform's binary as the download its package already names, and the
// site docs builds. It reads the packages as each platform publishes them
// and nothing they were assembled from, so the version holds exactly those
// bytes: it builds no framework and reads no tools. Packages that share a
// path must agree on its bytes, and no two may declare one platform.
func Unified(name string, packages []string, docs string) task.Task {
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
			return identity.Inputs{Arguments: []string{sdk.Repository}, Consumed: consumed}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			stage := filepath.Join(directory, "stage")
			if err := os.MkdirAll(filepath.Join(stage, PackageDirectory), 0755); err != nil {
				return nil, err
			}
			record := Record{Repository: sdk.Repository}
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
				part, err := join(unpacked, stage, &record)
				if err != nil {
					return nil, fmt.Errorf("join %s: %w", member, err)
				}
				if slices.ContainsFunc(parts, func(joined sdk.Part) bool { return joined.OS == part.OS }) {
					return nil, fmt.Errorf("join %s: another package already declares %s", member, part.OS)
				}
				parts = append(parts, part)
			}
			manifest := filepath.Join(stage, PackageDirectory, "Package.swift")
			if err := os.WriteFile(manifest, []byte(sdk.Manifest(parts)), 0644); err != nil {
				return nil, err
			}
			site, err := env.Fetch(ctx, docs, "site")
			if err != nil {
				return nil, err
			}
			if err := compress(site, filepath.Join(stage, DocsAsset)); err != nil {
				return nil, err
			}
			record.DocsVersionPlaceholder = docc.VersionPlaceholder
			return seal(stage, record, directory)
		},
	}
}

// join adds one platform's unpacked package to the staged release: its
// sources, its downloads and their records. It returns the platform's
// manifest section. The package is taken as its own record describes it:
// every download must be the bytes the record names and one the section
// declares, and the package may carry nothing its record leaves out.
func join(unpacked, stage string, record *Record) (sdk.Part, error) {
	data, err := os.ReadFile(filepath.Join(unpacked, RecordFile))
	if err != nil {
		return sdk.Part{}, err
	}
	var member Record
	if err := json.Unmarshal(data, &member); err != nil {
		return sdk.Part{}, fmt.Errorf("read its record: %w", err)
	}
	if member.Repository != record.Repository {
		return sdk.Part{}, fmt.Errorf("it is published in %s, not %s", member.Repository, record.Repository)
	}
	manifest, err := os.ReadFile(filepath.Join(unpacked, PackageDirectory, "Package.swift"))
	if err != nil {
		return sdk.Part{}, err
	}
	part, err := section(string(manifest))
	if err != nil {
		return sdk.Part{}, err
	}
	if len(member.Assets) == 0 || len(member.Assets) != strings.Count(part.Section, ".binaryTarget(") {
		return sdk.Part{}, fmt.Errorf("its record names %d downloads, which differs from its manifest", len(member.Assets))
	}
	entries, err := os.ReadDir(unpacked)
	if err != nil {
		return sdk.Part{}, err
	}
	for _, entry := range entries {
		name := entry.Name()
		if name != PackageDirectory && name != RecordFile && !slices.ContainsFunc(member.Assets, func(asset Asset) bool { return asset.Name == name }) {
			return sdk.Part{}, fmt.Errorf("it carries %s, which its record does not name", name)
		}
	}
	if err := merge(filepath.Join(unpacked, PackageDirectory), filepath.Join(stage, PackageDirectory), func(string) bool { return false }); err != nil {
		return sdk.Part{}, err
	}
	for _, asset := range member.Assets {
		if asset.Name != filepath.Base(asset.Name) || asset.Name == PackageDirectory || asset.Name == RecordFile || asset.Name == DocsAsset {
			return sdk.Part{}, fmt.Errorf("its record names the download %q", asset.Name)
		}
		file := filepath.Join(unpacked, asset.Name)
		checksum, err := sdk.SHA256File(file)
		if err != nil {
			return sdk.Part{}, err
		}
		if checksum != asset.Checksum {
			return sdk.Part{}, fmt.Errorf("%s is not the download its record names", asset.Name)
		}
		// SwiftPM downloads what the manifest names, and the publisher
		// uploads what the record names: both must be this file.
		url := "https://github.com/" + member.Repository + "/releases/download/" + asset.Tag + "/" + asset.Name
		if !strings.Contains(part.Section, "url: "+strconv.Quote(url)+", checksum: "+strconv.Quote(asset.Checksum)+")") {
			return sdk.Part{}, fmt.Errorf("its manifest does not download %s from the release its record names", asset.Name)
		}
		// A download two packages share is one release, named by its bytes.
		if index := slices.IndexFunc(record.Assets, func(joined Asset) bool { return joined.Name == asset.Name }); index >= 0 {
			if record.Assets[index] != asset {
				return sdk.Part{}, fmt.Errorf("the packages disagree on the download %s", asset.Name)
			}
			continue
		}
		if err := os.Rename(file, filepath.Join(stage, asset.Name)); err != nil {
			return sdk.Part{}, err
		}
		record.Assets = append(record.Assets, asset)
	}
	return part, nil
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
