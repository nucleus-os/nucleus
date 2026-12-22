package sdkrepo

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/release"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

// Open unpacks a release tree's archive, a platform's package or a joined
// release, into directory. It returns the record once every download it
// names is there with the checksum it names.
func Open(path, directory string) (release.Record, error) {
	if err := archive.Extract(path, directory); err != nil {
		return release.Record{}, err
	}
	data, err := os.ReadFile(filepath.Join(directory, release.RecordFile))
	if err != nil {
		return release.Record{}, err
	}
	var record release.Record
	if err := json.Unmarshal(data, &record); err != nil {
		return release.Record{}, fmt.Errorf("read the release's record: %w", err)
	}
	if len(record.Assets) == 0 {
		return release.Record{}, fmt.Errorf("the release records no download")
	}
	for _, asset := range record.Assets {
		if asset.Name != filepath.Base(asset.Name) {
			return release.Record{}, fmt.Errorf("the release's record names the download %q", asset.Name)
		}
		checksum, err := sdk.SHA256File(filepath.Join(directory, asset.Name))
		if err != nil {
			return release.Record{}, err
		}
		if checksum != asset.Checksum {
			return release.Record{}, fmt.Errorf("%s is not the download the release's record names", asset.Name)
		}
	}
	return record, nil
}
