package webapp

import (
	"encoding/json"
	"fmt"
	"os"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/sdkasset"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const assetName = "NucleusWeb-wasm32.tar.gz"
const descriptorName = "NucleusWeb.json"

type descriptor struct {
	Asset  string `json:"asset"`
	SHA256 string `json:"sha256"`
}

// Release names the unified desktop, Android and browser SDK.
const Release = "web.release"

// Candidate adds the browser download to the native SDK.
func Candidate(base string) task.Task {
	candidate := sdkasset.Addition{
		Recipe:       identity.Module + "/internal/webapp",
		Distribution: Distribution, Output: "archive",
		Asset: assetName, Descriptor: descriptorName, Verify: Verify,
	}.Candidate(Release, base)
	candidate.Role = role.Linux
	return candidate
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
	sum, err := sdk.SHA256File(path)
	if err != nil {
		return "", err
	}
	if desc.Asset != assetName || desc.SHA256 != sum {
		return "", fmt.Errorf("Web descriptor does not match release archive")
	}
	return sum, nil
}
