// Package environment owns the Linux role's build environment: the trees a
// root is made of, what the checkout pins each to, the lock that declares
// what those pins assemble to, and the assembly. It reads a signed archive
// index, resolves the packages a tree needs, and assembles each tree from
// verified bytes. No recipe imports it: a consumer keys on the digest the
// lock declares of a tree, never on how the tree was put together.
package environment

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

// Section is the account cache section that holds the trees, each
// extracted under its digest and read by every checkout of the account.
const Section = "environments"

// Checkout is a checkout's environment: its declaration, the lock that pins
// it, and where each tree comes from.
type Checkout struct {
	Workspace   string
	Declaration Declaration
	Lock        Lock

	origins []Origin
	archive Archive
	// declared holds each tree's digest once it is asked for: every Linux
	// task of a run reads the same few.
	mu    sync.Mutex
	asked map[string]answer
}

type answer struct {
	digest string
	err    error
}

// Open reads a checkout's environment.
func Open(workspace string) (*Checkout, error) {
	declaration, lock, err := Load(workspace)
	if err != nil {
		return nil, err
	}
	return &Checkout{Workspace: workspace, Declaration: declaration, Lock: lock, origins: Origins(), archive: Network{}}, nil
}

func (checkout *Checkout) origin(tree string) (Origin, error) {
	for _, origin := range checkout.origins {
		if origin.Name == tree {
			return origin, nil
		}
	}
	return Origin{}, fmt.Errorf("the environment has no tree %s", tree)
}

// pins is the digest of what the checkout pins a tree to.
func (checkout *Checkout) pins(origin Origin) (string, error) {
	pinned, err := origin.Pins(checkout)
	if err != nil {
		return "", fmt.Errorf("%s: %w", origin.Name, err)
	}
	hash := sha256.New()
	for _, pin := range pinned {
		// Each pin is counted, so no two lists run together into one.
		fmt.Fprintf(hash, "%d\n%s", len(pin), pin)
	}
	return hex.EncodeToString(hash.Sum(nil)), nil
}

// Digest returns the digest the lock declares of a tree. Every host derives
// it alike, and none needs the tree for it. It refuses a lock that was
// written for other pins than the checkout holds now, whose digest would
// name the tree those pins made.
func (checkout *Checkout) Digest(tree string) (string, error) {
	checkout.mu.Lock()
	defer checkout.mu.Unlock()
	if known, ok := checkout.asked[tree]; ok {
		return known.digest, known.err
	}
	digest, err := checkout.digest(tree)
	if checkout.asked == nil {
		checkout.asked = map[string]answer{}
	}
	checkout.asked[tree] = answer{digest: digest, err: err}
	return digest, err
}

func (checkout *Checkout) digest(tree string) (string, error) {
	origin, err := checkout.origin(tree)
	if err != nil {
		return "", err
	}
	pins, err := checkout.pins(origin)
	if err != nil {
		return "", err
	}
	assembled, ok := checkout.Lock.Assembled[tree]
	if !ok || assembled.Pins != pins {
		return "", fmt.Errorf("%s declares no digest of %s for the pins the checkout holds: "+
			"run `collider environment pin` on a Linux host and review the lock's change", LockFile, tree)
	}
	return assembled.Digest, nil
}

// build assembles a tree at root and seals it, and returns the digest of
// what it holds.
func (checkout *Checkout) build(ctx context.Context, origin Origin, root string) (string, error) {
	if runtime.GOOS != "linux" {
		return "", fmt.Errorf("%s is assembled on a Linux host, whose file names tell upper case from lower", origin.Name)
	}
	if err := origin.Assemble(ctx, checkout, root); err != nil {
		return "", fmt.Errorf("assemble %s: %w", origin.Name, err)
	}
	digest, err := archive.Seal(root)
	if err != nil {
		return "", fmt.Errorf("seal %s: %w", origin.Name, err)
	}
	return digest, nil
}

// Provision leases the account's copy of a tree, assembling it from its
// pins first when the account holds none. Nothing publishes a tree and
// nothing fetches one: every host reads the origins the checkout pins. An
// assembly whose bytes are not the ones the lock declares is refused and
// not kept, so every host that holds a tree under a digest holds the same
// bytes. assembling, when given, is called as an assembly starts, and what
// it returns as the assembly ends.
func (checkout *Checkout) Provision(ctx context.Context, tree string, assembling func() func(error)) (cache.Lease, error) {
	digest, err := checkout.Digest(tree)
	if err != nil {
		return cache.Lease{}, err
	}
	origin, err := checkout.origin(tree)
	if err != nil {
		return cache.Lease{}, err
	}
	store, err := cache.Open(Section)
	if err != nil {
		return cache.Lease{}, err
	}
	return store.Use(ctx, strings.TrimPrefix(digest, "sha256:"),
		// The store installs an entry whole or not at all.
		func(entry string) bool {
			info, err := os.Stat(entry)
			return err == nil && info.IsDir()
		},
		func(staging string) (err error) {
			if assembling != nil {
				done := assembling()
				defer func() { done(err) }()
			}
			assembled, err := checkout.build(ctx, origin, staging)
			if err != nil {
				return err
			}
			if assembled != digest {
				return fmt.Errorf("%s assembles to %s, and %s declares %s: an origin serves other bytes under a pin, or the assembly changed; "+
					"run `collider environment pin` and review the lock's change", tree, assembled, LockFile, digest)
			}
			return nil
		})
}

// Relock resolves the declared packages against the archive's signed
// indices, assembles every tree of the environment from the resulting
// pins, and returns the lock that declares both. Each tree is assembled in
// a directory of its own under scratch and removed once its digest is
// known: the first build that reads it assembles it again and must reach
// the same digest. assembled is told each tree's digest as it is recorded.
func Relock(ctx context.Context, workspace, scratch string, archive Archive, assembled func(tree, digest string)) (Lock, error) {
	return relock(ctx, workspace, scratch, archive, Origins(), assembled)
}

func relock(ctx context.Context, workspace, scratch string, archive Archive, origins []Origin, assembled func(tree, digest string)) (Lock, error) {
	declaration, err := ReadDeclaration(workspace)
	if err != nil {
		return Lock{}, err
	}
	keyring, err := os.ReadFile(filepath.Join(workspace, KeyringFile))
	if err != nil {
		return Lock{}, err
	}
	lock, err := declaration.Resolve(ctx, keyring, archive)
	if err != nil {
		return Lock{}, err
	}
	checkout := &Checkout{Workspace: workspace, Declaration: declaration, Lock: lock, origins: origins, archive: archive}
	lock.Assembled = map[string]Assembled{}
	for _, origin := range checkout.origins {
		pins, err := checkout.pins(origin)
		if err != nil {
			return Lock{}, err
		}
		directory := filepath.Join(scratch, origin.Name)
		if err := errors.Join(os.RemoveAll(directory), os.MkdirAll(directory, 0755)); err != nil {
			return Lock{}, err
		}
		digest, err := checkout.build(ctx, origin, filepath.Join(directory, "tree"))
		if err := errors.Join(err, os.RemoveAll(directory)); err != nil {
			return Lock{}, err
		}
		lock.Assembled[origin.Name] = Assembled{Pins: pins, Digest: digest}
		assembled(origin.Name, digest)
	}
	return lock, nil
}
