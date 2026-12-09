package sdkcheck

import (
	"archive/tar"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
)

// CheckPlatforms are the snapshot checks a filter can select.
var CheckPlatforms = []string{"linux", "macos"}

var checkedEntries = map[string][]string{
	"":      {"Package.swift"},
	"linux": {sdklayout.LinuxSkiaBundle + "/info.json"},
	"macos": {sdklayout.SkiaXCFramework + "/Info.plist"},
}

// CheckRecord is the passing result of a snapshot check.
type CheckRecord struct {
	Platforms []string `json:"platforms"`
	Entries   []string `json:"entries"`
	Verdict   string   `json:"verdict"`
}

// CheckSnapshot verifies that an exported snapshot carries the package
// manifest and each selected platform's binary artifact.
func CheckSnapshot(snapshot string, platforms []string) ([]byte, error) {
	if len(platforms) == 0 {
		return nil, fmt.Errorf("select at least one SDK platform to check")
	}
	required := slices.Clone(checkedEntries[""])
	for _, platform := range platforms {
		entries, ok := checkedEntries[platform]
		if !ok || platform == "" {
			return nil, fmt.Errorf("unknown SDK check platform %q", platform)
		}
		required = append(required, entries...)
	}
	file, err := os.Open(snapshot)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	present := make(map[string]bool)
	reader := tar.NewReader(file)
	for {
		header, err := reader.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, err
		}
		present[header.Name] = header.Typeflag == tar.TypeReg && header.Size > 0
	}
	var missing []string
	for _, entry := range required {
		if !present[entry] {
			missing = append(missing, entry)
		}
	}
	if len(missing) > 0 {
		return nil, fmt.Errorf("the SDK snapshot lacks %v", missing)
	}
	slices.Sort(required)
	return json.Marshal(CheckRecord{Platforms: platforms, Entries: required, Verdict: "pass"})
}
