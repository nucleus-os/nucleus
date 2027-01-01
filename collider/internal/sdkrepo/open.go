package sdkrepo

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

// Open unpacks a release tree's archive, a platform's package or a joined
// release, into directory. It returns the record once every download it
// names is there with the checksum it names.
func Open(path, directory string) (sdkformat.Record, error) {
	if err := archive.Extract(path, directory); err != nil {
		return sdkformat.Record{}, err
	}
	data, err := os.ReadFile(filepath.Join(directory, sdkformat.RecordFile))
	if err != nil {
		return sdkformat.Record{}, err
	}
	var record sdkformat.Record
	if err := json.Unmarshal(data, &record); err != nil {
		return sdkformat.Record{}, fmt.Errorf("read the release's record: %w", err)
	}
	if len(record.Assets) == 0 {
		return sdkformat.Record{}, fmt.Errorf("the release records no download")
	}
	for _, asset := range record.Assets {
		if asset.Name != filepath.Base(asset.Name) {
			return sdkformat.Record{}, fmt.Errorf("the release's record names the download %q", asset.Name)
		}
		checksum, err := sdkformat.SHA256File(filepath.Join(directory, asset.Name))
		if err != nil {
			return sdkformat.Record{}, err
		}
		if checksum != asset.Checksum {
			return sdkformat.Record{}, fmt.Errorf("%s is not the download the release's record names", asset.Name)
		}
	}
	return record, nil
}
