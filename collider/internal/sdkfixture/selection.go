// Package sdkfixture selects the SDK for a disposable consumer project.
// Application manifests and locks belong to their own repositories.
package sdkfixture

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
)

const (
	URL = "https://github.com/bitmeadowhq/bitmeadow-sdk"
	// Version and Revision identify a directly mounted artifact when no
	// SwiftPM repository exists. The task key includes the artifact digest.
	Version  = "0.0.0-candidate"
	Revision = "0000000000000000000000000000000000000000"
)

var candidate = regexp.MustCompile(`\.package\s*\(\s*url:\s*"` + regexp.QuoteMeta(URL) + `"\s*,\s*exact:\s*"` + regexp.QuoteMeta(Version) + `"\s*\)`)

// Validate requires one candidate dependency before a fixture can be staged.
func Validate(manifest []byte) error {
	if bytes.Count(manifest, []byte(URL)) != 1 || !candidate.Match(manifest) {
		return fmt.Errorf("SDK fixtures require exactly one %s dependency at exact: %q", URL, Version)
	}
	return nil
}

// Select binds a scratch copy to the version of its local SwiftPM mirror.
// No fixture may bring a previously resolved version into qualification.
func Select(dir, version string) error {
	lock := filepath.Join(dir, "Package.resolved")
	if _, err := os.Lstat(lock); err == nil {
		return fmt.Errorf("unexpected %s: SDK fixtures resolve only in staging", lock)
	} else if !os.IsNotExist(err) {
		return err
	}
	path := filepath.Join(dir, "Package.swift")
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if err := Validate(data); err != nil {
		return fmt.Errorf("%s: %w", path, err)
	}
	if version == Version {
		return nil
	}
	bound := candidate.ReplaceAllFunc(data, func(dependency []byte) []byte {
		return bytes.Replace(dependency, []byte(Version), []byte(version), 1)
	})
	return os.WriteFile(path, bound, 0644)
}

// Lock records the selection for CLI consumers without a SwiftPM target.
// Desktop consumers let SwiftPM write the lock against their local mirror.
func Lock(dir, version, revision string) error {
	if err := Select(dir, version); err != nil {
		return err
	}
	data, err := json.Marshal(map[string]any{
		"version": 3,
		"pins": []any{map[string]any{
			"identity": "bitmeadow-sdk", "kind": "remoteSourceControl", "location": URL,
			"state": map[string]string{"revision": revision, "version": version},
		}},
	})
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(dir, "Package.resolved"), data, 0644)
}
