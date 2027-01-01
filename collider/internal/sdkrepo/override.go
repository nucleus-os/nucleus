package sdkrepo

import (
	"crypto/sha256"
	"encoding/base32"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

// WindowsWorkspace returns the private store and entry for native Windows.
// Leave room for SwiftPM intermediates on paths subject to MAX_PATH.
// Hash both complete identities into a compact
// case-insensitive name. The separate store also isolates Windows from Proton.
func WindowsWorkspace(base, project, selection string) (string, string) {
	key := sha256.Sum256([]byte(project + "\x00" + selection))
	return filepath.Join(base, "bitmeadow", "w"), base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(key[:16])
}

// SwiftPMPaths isolates the build, downloaded artifacts and trust state
// used by the candidate's manifest and build tools.
func SwiftPMPaths(root string) []string {
	var args []string
	for _, flag := range []string{"scratch", "cache", "security", "config"} {
		args = append(args, "--"+flag+"-path", filepath.Join(root, flag))
	}
	return args
}

// Mount gives a checked SDK archive the identity of the public package.
// Point binary targets at verified local ZIPs. Replaying the download cache
// would make SwiftPM encode a URL and the workspace path into one lock name.
func Mount(path, directory string) (string, error) {
	record, err := Open(path, directory)
	if err != nil {
		return "", err
	}
	local := filepath.Join(directory, "bitmeadow-sdk")
	if err := os.Rename(filepath.Join(directory, sdkformat.PackageDirectory), local); err != nil {
		return "", err
	}
	manifest := filepath.Join(local, "Package.swift")
	data, err := os.ReadFile(manifest)
	if err != nil {
		return "", err
	}
	var code strings.Builder
	count := 0
	code.WriteString("\nlet bitmeadowArchives: [String: (String, String)] = [\n")
	for _, asset := range record.Assets {
		if asset.Descriptor != "" {
			continue
		}
		if err := os.Rename(filepath.Join(directory, asset.Name), filepath.Join(local, asset.Name)); err != nil {
			return "", err
		}
		count++
		fmt.Fprintf(&code, "    %q: (%q, %q),\n", sdkformat.DownloadURL(asset.Name), asset.Name, asset.Checksum)
	}
	if count == 0 {
		return "", fmt.Errorf("candidate has no SwiftPM binary targets")
	}
	code.WriteString(`]
for (index, target) in package.targets.enumerated() where target.type == .binary {
    guard let url = target.url, let (file, checksum) = bitmeadowArchives[url], target.checksum == checksum else {
        fatalError("Missing or mismatched candidate archive for " + target.name)
    }
    package.targets[index] = .binaryTarget(name: target.name, path: file)
}
`)
	return local, os.WriteFile(manifest, append(data, code.String()...), 0644)
}

// Override evaluates the application's manifest in a scratch package.
// Change only its direct Bitmeadow dependency before SwiftPM resolves it.
func Override(manifest []byte, local string) []byte {
	return append(manifest, fmt.Appendf(nil, `
let bitmeadowDependencies = package.dependencies.indices.filter { index in
    guard case .sourceControl(_, let location, _) = package.dependencies[index].kind else { return false }
    return ["https://github.com/bitmeadowhq/bitmeadow-sdk", "https://github.com/bitmeadowhq/bitmeadow-sdk.git"].contains(location)
}
guard bitmeadowDependencies.count == 1 else {
    fatalError("Expected one direct dependency on bitmeadowhq/bitmeadow-sdk")
}
package.dependencies[bitmeadowDependencies[0]] = .package(path: %s)
`, strconv.Quote(filepath.ToSlash(local)))...)
}
