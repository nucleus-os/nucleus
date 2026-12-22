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

// Candidate adds the browser download to an existing release for local
// consumer qualification. Selecting a native release never selects Web.
func Candidate(base string) task.Task {
	candidate := sdkasset.Addition{
		Recipe:       identity.Module + "/internal/webapp",
		Distribution: Distribution, Output: "archive",
		Asset: assetName, Descriptor: descriptorName, Verify: verify,
	}.Candidate("web.release", base)
	candidate.Role = role.Linux
	return candidate
}

func verify(path, meta string) (string, error) {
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
