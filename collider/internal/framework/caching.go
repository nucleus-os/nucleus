package framework

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"
	"runtime"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// ModuleCacheSection is the account cache section holding each toolchain's
// module cache: the Clang modules and the Swift modules built from SDK
// interfaces that every compile imports. Compiles share their toolchain's
// cache, so a framework that recompiles after an edit rebuilds none of the
// modules it imports. The cache only speeds a compile: task keys decide
// what runs, and the compiler validates each cached module against the
// headers and interfaces it was built from.
const ModuleCacheSection = "module-cache"

// moduleCachePath is where a Linux root mounts its module cache.
const moduleCachePath = "/var/cache/swift-modules"

// moduleCache leases chain's module cache, which stays until release, and
// returns its path as chain's commands name it. Off the Mac the cache
// belongs to chain's trees, which hold the compiler and every header a
// cached module was built from, and a Linux root mounts it at one path. A
// Mac's or a Windows root cannot show it at another path than the
// account's, so a confined compile names the cache where it is and its root
// lets it write there.
func moduleCache(ctx context.Context, env *task.Env, chain toolchain) (string, func(), error) {
	identity := sha256.New()
	if chain.platform == MacOS {
		command := exec.CommandContext(ctx, chain.swiftc, "--version")
		command.Env = chain.variables
		version, err := command.Output()
		if err != nil {
			return "", nil, fmt.Errorf("%s --version: %w", chain.swiftc, err)
		}
		// Modules belong to the compiler that built them, and a confined
		// compiler's to compiles that saw what it sees.
		identity.Write(append([]byte(chain.swiftc+"\x00"), version...))
		if chain.root != nil {
			identity.Write([]byte("\x00confined"))
		}
	} else {
		// The Windows role declares its trees in the baseline, by version
		// and digest; Linux roots, in the checkout's environment.
		declared := env.Declared
		if runtime.GOOS == "windows" {
			declared = env.Baseline.Tool
		}
		for _, tree := range chain.trees {
			digest, err := declared(tree)
			if err != nil {
				return "", nil, err
			}
			identity.Write([]byte(digest + "\x00"))
		}
	}
	store, err := cache.Open(ModuleCacheSection)
	if err != nil {
		return "", nil, err
	}
	lease, err := store.Use(ctx, "swift-"+hex.EncodeToString(identity.Sum(nil)[:8]), func(entry string) bool {
		info, err := os.Stat(entry)
		return err == nil && info.IsDir()
	}, func(staging string) error {
		return os.Mkdir(staging, 0755)
	})
	if err != nil {
		return "", nil, err
	}
	if chain.root == nil {
		return lease.Path, lease.Release, nil
	}
	if runtime.GOOS != "linux" {
		chain.root.Write(lease.Path)
		return lease.Path, lease.Release, nil
	}
	chain.root.Binds = append(chain.root.Binds, process.Bind{Source: lease.Path, Target: moduleCachePath, Writable: true})
	return moduleCachePath, lease.Release, nil
}
