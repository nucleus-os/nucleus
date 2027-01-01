package compile

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"os"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

// ModuleCacheSection is the account cache section holding each toolchain's
// module cache: the Clang modules and the Swift modules built from SDK
// interfaces that every compile imports. Compiles share their toolchain's
// cache, so a framework that recompiles after an edit rebuilds none of the
// modules it imports. The cache only speeds a compile: task keys decide
// what runs, and the compiler validates each cached module against the
// headers and interfaces it was built from.
const ModuleCacheSection = "module-cache"

// moduleCache leases the module cache of host's compiler, which stays until
// release, and returns its path as the compile's commands name it.
func moduleCache(ctx context.Context, host Host) (string, func(), error) {
	compiler, err := host.Compiler(ctx)
	if err != nil {
		return "", nil, err
	}
	identity := sha256.Sum256(compiler)
	store, err := cache.Open(ModuleCacheSection)
	if err != nil {
		return "", nil, err
	}
	lease, err := store.Use(ctx, "swift-"+hex.EncodeToString(identity[:8]), func(entry string) bool {
		info, err := os.Stat(entry)
		return err == nil && info.IsDir()
	}, func(staging string) error {
		return os.Mkdir(staging, 0755)
	})
	if err != nil {
		return "", nil, err
	}
	return host.ShowModules(lease.Path), lease.Release, nil
}
