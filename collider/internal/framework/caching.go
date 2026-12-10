package framework

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

// ModuleCacheSection is the account cache section holding each toolchain's
// module cache: the Clang modules and the Swift modules built from SDK
// interfaces that every compile imports. Compiles share their toolchain's
// cache, so a framework that recompiles after an edit rebuilds none of the
// modules it imports. The cache only speeds a compile: task keys decide
// what runs, and the compiler validates each cached module against the
// headers and interfaces it was built from.
const ModuleCacheSection = "module-cache"

// moduleCache leases chain's module cache, which stays until release, and
// returns its path.
func moduleCache(ctx context.Context, chain toolchain) (string, func(), error) {
	command := exec.CommandContext(ctx, chain.swiftc, "--version")
	command.Env = chain.variables
	version, err := command.Output()
	if err != nil {
		return "", nil, fmt.Errorf("%s --version: %w", chain.swiftc, err)
	}
	store, err := cache.Open(ModuleCacheSection)
	if err != nil {
		return "", nil, err
	}
	// Modules belong to the compiler that built them.
	digest := sha256.Sum256(append([]byte(chain.swiftc+"\x00"), version...))
	lease, err := store.Use(ctx, "swift-"+hex.EncodeToString(digest[:8]), func(entry string) bool {
		info, err := os.Stat(entry)
		return err == nil && info.IsDir()
	}, func(staging string) error {
		return os.Mkdir(staging, 0755)
	})
	if err != nil {
		return "", nil, err
	}
	return lease.Path, lease.Release, nil
}
