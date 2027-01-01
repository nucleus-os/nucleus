package androidapp

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"os"
)

// BundleName is the root of the release archive and the asset name without .zip.
const BundleName = "BitmeadowAndroid-arm64-v8a"

// DescriptorName is the file in the SDK commit selected by SwiftPM.
const DescriptorName = "BitmeadowAndroid.json"

// Descriptor binds the version's single Android asset to its inner manifest.
// The tag and commit come from SwiftPM, so the asset needs no self-reference.
type Descriptor struct {
	Asset          string `json:"asset"`
	SHA256         string `json:"sha256"`
	ManifestSHA256 string `json:"manifestSHA256"`
}

// CopyDigest streams a release asset and returns the digest of those exact bytes.
func CopyDigest(dst io.Writer, path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(io.MultiWriter(dst, h), f); err != nil {
		return "", err
	}
	return fmt.Sprintf("%x", h.Sum(nil)), nil
}

// Describe creates the package metadata from the finished archive and manifest.
func Describe(path string, manifest []byte) ([]byte, error) {
	sum, err := CopyDigest(io.Discard, path)
	if err != nil {
		return nil, err
	}
	return json.MarshalIndent(Descriptor{BundleName + ".zip", sum, fmt.Sprintf("%x", sha256.Sum256(manifest))}, "", "  ")
}
