package sdkrepo

import (
	"context"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

// A Staged release resolves as a public version does, before it is one.
type Staged struct {
	// Mirror is the URL of the repository that stands in for the public one.
	Mirror string
	// Version is the one its tag names.
	Version string
	// Installed are the downloads the Nucleus CLI installs, which SwiftPM
	// does not fetch, as files under Directory.
	Installed []release.Asset
	Directory string
}

var outsideIdentifier = regexp.MustCompile(`[^A-Za-z0-9_]`)

// Stage makes the release tree archived at path resolvable by SwiftPM. Its
// package becomes a repository in directory, and each binary goes where
// SwiftPM keeps what it has downloaded, under the address the manifest
// names. SwiftPM finds each one there as though it had fetched it, and still
// checks it against the manifest's checksum. SwiftPM names a cached download
// by its address with every character outside an identifier replaced. An
// address it does not find has no server to answer it yet, so a binary that
// is missed fails the resolution. cache is the --cache-path of the commands
// that resolve it, which must not disable the dependency cache.
func Stage(ctx context.Context, path, directory, cache string) (Staged, error) {
	staged, err := prepare(path, directory, cache)
	if err != nil {
		return Staged{}, err
	}
	tree := filepath.Join(directory, "package.tar")
	if err := archive.Write(filepath.Join(staged.Directory, release.PackageDirectory), tree); err != nil {
		return Staged{}, err
	}
	repository := filepath.Join(directory, "repository")
	if staged.Version, err = Materialize(ctx, tree, repository); err != nil {
		return Staged{}, err
	}
	staged.Mirror, err = fileURL(filepath.Join(repository, "nucleus-sdk.git"))
	return staged, err
}

func prepare(path, directory, cache string) (Staged, error) {
	unpacked := filepath.Join(directory, "release")
	if err := os.MkdirAll(directory, 0755); err != nil {
		return Staged{}, err
	}
	record, err := Open(path, unpacked)
	if err != nil {
		return Staged{}, err
	}
	artifacts := filepath.Join(cache, "artifacts")
	if err := os.MkdirAll(artifacts, 0755); err != nil {
		return Staged{}, err
	}
	staged := Staged{Directory: unpacked}
	for _, asset := range record.Assets {
		if asset.Descriptor != "" {
			staged.Installed = append(staged.Installed, asset)
			continue
		}
		key := outsideIdentifier.ReplaceAllString(sdk.DownloadURL(asset.Name), "_")
		if err := os.Rename(filepath.Join(unpacked, asset.Name), filepath.Join(artifacts, key)); err != nil {
			return Staged{}, err
		}
	}
	return staged, nil
}

// fileURL names a local path as a URL, whose path starts with a slash on
// Windows too: file:///C:/directory.
func fileURL(path string) (string, error) {
	path, err := filepath.Abs(path)
	if err != nil {
		return "", err
	}
	return (&url.URL{Scheme: "file", Path: "/" + strings.TrimPrefix(filepath.ToSlash(path), "/")}).String(), nil
}
