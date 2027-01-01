package androidapp

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

// Installation binds a trusted SDK package revision to the SHA-256 of its
// Android manifest. Each installed version carries its own receipt.
type Installation struct {
	Revision       string `json:"revision"`
	ManifestSHA256 string `json:"manifestSHA256"`
}

// Requirements describes the toolchain and ABI selected by the SDK.
type Requirements struct {
	Swift, CompilerSHA256, AndroidSDKSHA256, ABI, Target, MinSDK, NDK, JDK, Gradle, AGP, BuildTools string
}

// Manifest binds one SDK and AAR to the same requirements.
type Manifest struct {
	Requirements Requirements
	SHA256       map[string]string
}

// Artifacts computes the complete digest set of a native SDK and AAR.
func Artifacts(tree, aar string) (map[string]string, error) {
	sums := map[string]string{}
	hash := func(name, path string) error {
		file, err := os.Open(path)
		if err != nil {
			return err
		}
		defer file.Close()
		h := sha256.New()
		if _, err = io.Copy(h, file); err != nil {
			return err
		}
		sums[name] = fmt.Sprintf("%x", h.Sum(nil))
		return nil
	}
	if err := hash("bitmeadow.aar", aar); err != nil {
		return nil, err
	}
	err := filepath.WalkDir(tree, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			return nil
		}
		if !d.Type().IsRegular() {
			return fmt.Errorf("unexpected SDK entry %s", path)
		}
		rel, err := filepath.Rel(tree, path)
		if err != nil {
			return err
		}
		return hash("arm64-v8a/"+filepath.ToSlash(rel), path)
	})
	if err != nil {
		return nil, err
	}
	for _, file := range []string{"libBitmeadow.a", "Modules/Bitmeadow.swiftinterface", "JNI.ld", "JNI.exports", BridgeSO} {
		if sums["arm64-v8a/"+file] == "" {
			return nil, fmt.Errorf("missing ABI arm64-v8a file %s", file)
		}
	}
	return sums, nil
}

// Verify checks the complete pair against the trusted SDK manifest before linking.
func Verify(manifest []byte, want Requirements, tree, aar string) error {
	var c Manifest
	if err := json.Unmarshal(manifest, &c); err != nil {
		return err
	}
	r := c.Requirements
	switch {
	case r.ABI != want.ABI:
		return fmt.Errorf("missing ABI %s", want.ABI)
	case r.Swift != want.Swift || r.CompilerSHA256 != want.CompilerSHA256:
		return fmt.Errorf("Swift compiler mismatch: expected %s (%s), got %s (%s)", want.Swift, want.CompilerSHA256, r.Swift, r.CompilerSHA256)
	case r != want:
		return fmt.Errorf("Android toolchain mismatch: expected %+v, got %+v", want, r)
	}
	sums, err := Artifacts(tree, aar)
	if err != nil {
		return err
	}
	for file, digest := range c.SHA256 {
		if sums[file] == "" {
			return fmt.Errorf("missing SDK artifact %s", file)
		}
		if sums[file] != digest {
			return fmt.Errorf("checksum mismatch for %s", file)
		}
	}
	if len(sums) != len(c.SHA256) {
		return fmt.Errorf("unlisted Android SDK artifact")
	}
	return nil
}
