package webapp

import (
	"compress/gzip"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

// The published commit names the archive. The archive has no dependency
// on the release number or the commit that will eventually select it.
func seal(dir, tree string) (map[string]string, error) {
	path := filepath.Join(dir, assetName)
	file, err := os.Open(tree)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	out, err := os.Create(path)
	if err != nil {
		return nil, err
	}
	hash := sha256.New()
	stream := gzip.NewWriter(io.MultiWriter(out, hash))
	_, err = io.Copy(stream, file)
	if err := errors.Join(err, stream.Close(), out.Close()); err != nil {
		return nil, err
	}
	data, err := json.MarshalIndent(descriptor{assetName, fmt.Sprintf("%x", hash.Sum(nil))}, "", "  ")
	if err != nil {
		return nil, err
	}
	descriptor := filepath.Join(dir, descriptorName)
	if err := os.WriteFile(descriptor, append(data, '\n'), 0644); err != nil {
		return nil, err
	}
	return map[string]string{"tree": tree, "archive": path, "descriptor": descriptor}, nil
}
