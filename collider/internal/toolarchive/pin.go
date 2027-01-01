// Package toolarchive stages verified tool distributions for Collider and Bitmeadow.
package toolarchive

import (
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
)

// Android is the Linux tool selection shipped inside a verified Android SDK.
type Android struct {
	Swift         Pin `json:"linuxToolchain"`
	SwiftSDK      Pin `json:"androidSDK"`
	NDK           Pin `json:"androidNDK"`
	Platform      Pin `json:"androidPlatform"`
	BuildTools    Pin `json:"androidBuildTools"`
	PlatformTools Pin `json:"platformTools"`
	Gradle        Pin `json:"gradle"`
}

// Pin is one archive the toolchain inputs pin: upstream's own build,
// named by address and digest, and where its one directory's contents go
// in the tree they make. Files are written beside those contents: what
// upstream's installer generates when it unpacks the archive, such as the
// description an Android SDK component is found by.
type Pin struct {
	URL    string            `json:"url"`
	SHA256 string            `json:"sha256"`
	Path   string            `json:"path"`
	Files  map[string]string `json:"files"`
}

// Place unpacks one verified archive and adds its declared installer metadata.
func (entry Pin) Place(name, source, unpacked, root string) error {
	if entry.Path != "" && !filepath.IsLocal(entry.Path) {
		return fmt.Errorf("invalid %s path", name)
	}
	for file := range entry.Files {
		if !filepath.IsLocal(file) {
			return fmt.Errorf("invalid %s metadata path", name)
		}
	}
	var err error
	if strings.HasSuffix(entry.URL, ".zip") {
		err = archive.Unzip(source, unpacked)
	} else {
		err = archive.Extract(source, unpacked)
	}

	if err != nil {
		return fmt.Errorf("unpack %s: %w", name, err)
	}
	// An upstream archive holds one directory named for its release.
	entries, err := os.ReadDir(unpacked)
	if err != nil {
		return err
	}
	if len(entries) != 1 || !entries[0].IsDir() {
		return fmt.Errorf("the %s archive holds %d entries, not its one directory", name, len(entries))
	}
	destination := filepath.Join(root, entry.Path)
	if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
		return err
	}
	if err := os.Rename(filepath.Join(unpacked, entries[0].Name()), destination); err != nil {
		return fmt.Errorf("place %s: %w", name, err)
	}
	for _, file := range slices.Sorted(maps.Keys(entry.Files)) {
		path := filepath.Join(destination, file)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			return err
		}
		// A file the archive holds is upstream's, and a
		// declaration never replaces it.
		generated, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0644)
		if err != nil {
			return fmt.Errorf("write %s into %s: %w", file, name, err)
		}
		_, err = generated.WriteString(entry.Files[file])
		if err := errors.Join(err, generated.Close()); err != nil {
			return fmt.Errorf("write %s into %s: %w", file, name, err)
		}
	}
	return nil
}
