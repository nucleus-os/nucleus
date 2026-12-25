package sdkrepo

import (
	"crypto/sha256"
	"encoding/base32"
	"fmt"
	"os"
	"path/filepath"
	"strconv"

	"github.com/nucleus-os/nucleus/collider/internal/sdkformat"
)

// WindowsWorkspace returns the private store and entry for native Windows.
// SwiftPM puts the full cache path and download URL into a temporary lock
// name subject to MAX_PATH. Hash both complete identities into a compact
// case-insensitive name. The separate store also isolates Windows from Proton.
func WindowsWorkspace(base, project, selection string) (string, string) {
	key := sha256.Sum256([]byte(project + "\x00" + selection))
	return filepath.Join(base, "nucleus", "w"), base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(key[:16])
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

// Mount installs verified downloads in a private SwiftPM cache and gives
// the local dependency the same package identity as the public URL.
func Mount(path, directory, cache string) (string, error) {
	staged, err := prepare(path, directory, cache)
	if err != nil {
		return "", err
	}
	local := filepath.Join(directory, "nucleus-sdk")
	return local, os.Rename(filepath.Join(staged.Directory, sdkformat.PackageDirectory), local)
}

// Override evaluates the application's manifest in a scratch package.
// Change only its direct Nucleus dependency before SwiftPM resolves it.
func Override(manifest []byte, local string) []byte {
	return append(manifest, fmt.Appendf(nil, `
let nucleusDependencies = package.dependencies.indices.filter { index in
    guard case .sourceControl(_, let location, _) = package.dependencies[index].kind else { return false }
    return ["https://github.com/nucleus-os/nucleus-sdk", "https://github.com/nucleus-os/nucleus-sdk.git"].contains(location)
}
guard nucleusDependencies.count == 1 else {
    fatalError("Expected one direct dependency on nucleus-os/nucleus-sdk")
}
package.dependencies[nucleusDependencies[0]] = .package(path: %s)
`, strconv.Quote(filepath.ToSlash(local)))...)
}
