// Package androidrelease assembles Android's package of the SDK from the
// distribution the Bitmeadow CLI installs.
package androidrelease

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/release"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Package is the task that assembles Android's package. Only the descriptor
// enters Git. The archive is a release asset.
func Package(name string) task.Task {
	return release.Download{
		Platform:     "Android",
		Recipe:       identity.Module + "/internal/androidrelease",
		Distribution: "android.distribution", Output: "zip",
		Asset: androidapp.BundleName + ".zip", Descriptor: androidapp.DescriptorName,
		Verify: func(path, meta string) (string, error) {
			desc, err := verify(path, meta)
			return desc.SHA256, err
		},
	}.Package(name)
}

// Verify the two links that cross the package boundary. The standalone
// consumer separately installs and checks every file in this distribution.
func verify(path, meta string) (androidapp.Descriptor, error) {
	var desc androidapp.Descriptor
	data, err := os.ReadFile(meta)
	if err != nil {
		return desc, err
	}
	if err := json.Unmarshal(data, &desc); err != nil {
		return desc, err
	}
	z, err := zip.OpenReader(path)
	if err != nil {
		return desc, err
	}
	defer z.Close()
	f, err := z.Open(androidapp.BundleName + "/android-sdk.json")
	if err != nil {
		return desc, err
	}
	defer f.Close()
	manifest, err := io.ReadAll(f)
	if err != nil {
		return desc, err
	}
	expected, err := androidapp.Describe(path, manifest)
	if err != nil {
		return desc, err
	}
	if !bytes.Equal(data, expected) {
		return desc, fmt.Errorf("Android descriptor does not match release ZIP and manifest")
	}
	return desc, nil
}
