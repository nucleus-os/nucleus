// Package sdkformat defines the format shared by CI and standalone consumers.
package sdkformat

import (
	"crypto/sha256"
	"encoding/hex"
	"io"
	"os"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdklayout"
)

const Repository = "bitmeadowhq/bitmeadow-sdk"
const PackageDirectory = "package"
const RecordFile = "release.json"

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
	// Descriptor is the package's file that binds a download the Bitmeadow
	// CLI installs to the SDK's commit. SwiftPM's have none: the manifest
	// names them.
	Descriptor string `json:"descriptor,omitempty"`
}

// DownloadURL is where SwiftPM downloads a file a version names: that
// version's own GitHub release. The publisher knows the version and fills it
// in for the placeholder.
func DownloadURL(asset string) string {
	return "https://github.com/" + Repository + "/releases/download/" + sdklayout.VersionPlaceholder + "/" + asset
}

// SHA256File returns the checksum SwiftPM uses for a downloaded archive.
func SHA256File(path string) (string, error) {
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
