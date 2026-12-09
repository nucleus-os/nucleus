// Package release assembles the published form of the SDK: the package
// tree its repository carries, the binary assets its manifest downloads, and
// the documentation site.
package release

import (
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/docc"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/release"

// Repository is the GitHub repository the SDK publishes to.
const Repository = "nucleus-os/nucleus-sdk"

// The release tree's entries beside the package.
const (
	PackageDirectory = "package"
	SkiaAsset        = sdklayout.SkiaXCFramework + ".zip"
	DocsAsset        = "docs.tar.gz"
	RecordFile       = "release.json"
)

// Record describes a release tree to the step that publishes it.
type Record struct {
	Repository string `json:"repository"`
	// BinaryTag is the GitHub release holding the binary assets. It is
	// derived from their checksums, so an unchanged XCFramework reuses it.
	BinaryTag              string   `json:"binaryTag"`
	Assets                 []Asset  `json:"assets"`
	DocsVersionPlaceholder string   `json:"docsVersionPlaceholder"`
	PackageEntries         []string `json:"packageEntries"`
}

// Asset is a binary target archive and the checksum SwiftPM verifies.
type Asset struct {
	Name     string `json:"name"`
	Checksum string `json:"checksum"`
}

// Release turns the exported snapshot into the release tree. The Linux
// artifact bundle stays in the package; the XCFramework, which SwiftPM can
// only consume as a binary target from a path or a URL, becomes a
// checksummed download.
func Release(name, export, docs string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.MacOS,
		Needs:   []string{export, docs},
		Recipe:  recipe,
		Outputs: []string{"release"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			var err error
			if consumed["snapshot"], err = env.Digest(export, "snapshot"); err != nil {
				return identity.Inputs{}, err
			}
			consumed["site"], err = env.Digest(docs, "site")
			return identity.Inputs{Arguments: []string{Repository}, Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			snapshot, err := env.Fetch(ctx, export, "snapshot")
			if err != nil {
				return nil, err
			}
			site, err := env.Fetch(ctx, docs, "site")
			if err != nil {
				return nil, err
			}
			stage := filepath.Join(directory, "stage")
			pkg := filepath.Join(stage, PackageDirectory)
			if err := os.Mkdir(stage, 0755); err != nil {
				return nil, err
			}
			if err := archive.Extract(snapshot, pkg); err != nil {
				return nil, err
			}
			framework := filepath.Join(pkg, sdklayout.SkiaXCFramework)
			asset := filepath.Join(stage, SkiaAsset)
			if err := archive.WriteZip(framework, asset); err != nil {
				return nil, err
			}
			if err := os.RemoveAll(framework); err != nil {
				return nil, err
			}
			checksum, err := sha256File(asset)
			if err != nil {
				return nil, err
			}
			tag := BinaryTag([]string{checksum})
			if err := pointAtAsset(filepath.Join(pkg, "Package.swift"), AssetURL(tag, SkiaAsset), checksum); err != nil {
				return nil, err
			}
			if err := compress(site, filepath.Join(stage, DocsAsset)); err != nil {
				return nil, err
			}
			entries, err := os.ReadDir(pkg)
			if err != nil {
				return nil, err
			}
			record := Record{
				Repository: Repository, BinaryTag: tag,
				Assets:                 []Asset{{Name: SkiaAsset, Checksum: checksum}},
				DocsVersionPlaceholder: docc.VersionPlaceholder,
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

// BinaryTag names the GitHub release that holds assets with these checksums.
func BinaryTag(checksums []string) string {
	digest := sha256.Sum256([]byte(strings.Join(checksums, "\n")))
	return "nucleus-skia-" + hex.EncodeToString(digest[:])[:16]
}

// AssetURL is where SwiftPM downloads a release asset.
func AssetURL(tag, asset string) string {
	return "https://github.com/" + Repository + "/releases/download/" + tag + "/" + asset
}

// pointAtAsset replaces the manifest's local XCFramework with the download.
func pointAtAsset(manifest, url, checksum string) error {
	data, err := os.ReadFile(manifest)
	if err != nil {
		return err
	}
	local := `.binaryTarget(name: "NucleusSkia", path: "` + sdklayout.SkiaXCFramework + `")`
	if strings.Count(string(data), local) != 1 {
		return fmt.Errorf("the exported manifest does not declare %s exactly once", local)
	}
	remote := `.binaryTarget(name: "NucleusSkia", url: ` + strconv.Quote(url) + `, checksum: ` + strconv.Quote(checksum) + `)`
	return os.WriteFile(manifest, []byte(strings.Replace(string(data), local, remote, 1)), 0644)
}

func sha256File(path string) (string, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		return "", err
	}
	return hex.EncodeToString(hash.Sum(nil)), nil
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
