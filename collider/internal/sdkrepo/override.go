package sdkrepo

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"

	"github.com/nucleus-os/nucleus/collider/internal/sdkformat"
)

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
