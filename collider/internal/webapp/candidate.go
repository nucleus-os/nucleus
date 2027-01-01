package webapp

import (
	"encoding/json"
	"fmt"
	"os"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/release"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const assetName = "BitmeadowWeb-wasm32.tar.gz"
const descriptorName = "BitmeadowWeb.json"

type descriptor struct {
	Asset  string `json:"asset"`
	SHA256 string `json:"sha256"`
}

// Package is the task that assembles the browser's package of the SDK from
// the archive the Bitmeadow CLI downloads.
func Package(name string) task.Task {
	return release.Download{
		Platform:     "Web",
		Recipe:       identity.Module + "/internal/webapp",
		Distribution: Distribution, Output: "archive",
		Asset: assetName, Descriptor: descriptorName, Verify: Verify,
	}.Package(name)
}

// Verify binds a browser archive to its SwiftPM descriptor.
func Verify(path, meta string) (string, error) {
	data, err := os.ReadFile(meta)
	if err != nil {
		return "", err
	}
	var desc descriptor
	if err := json.Unmarshal(data, &desc); err != nil {
		return "", err
	}
	sum, err := sdkformat.SHA256File(path)
	if err != nil {
		return "", err
	}
	if desc.Asset != assetName || desc.SHA256 != sum {
		return "", fmt.Errorf("Web descriptor does not match release archive")
	}
	return sum, nil
}
