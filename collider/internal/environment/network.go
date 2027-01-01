package environment

import (
	"context"
	"errors"
	"fmt"
	"sync"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
)

// signedLimit bounds a suite's signed index, which nothing pins before its
// signature is checked. Ubuntu's are a seventh of a megabyte.
const signedLimit = 16 << 20

// Network reads an archive over HTTPS, keeping pinned files in the account
// cache's downloads.
type Network struct{}

func (Network) Signed(ctx context.Context, url string) ([]byte, error) {
	return acquire.Read(ctx, url, signedLimit)
}

func (Network) Pinned(ctx context.Context, url, sha256 string) (string, func(), error) {
	lease, err := acquire.Fetch(ctx, url, sha256)
	if err != nil {
		return "", nil, err
	}
	return lease.Path, lease.Release, nil
}

// Fetch leases the verified archive of every pinned package of a tree and
// returns each by package name. It asks the archive as it is today first,
// when the declaration names it, and the dated archive for a package the
// first no longer holds. The caller releases the leases once the tree is
// assembled.
func (declaration Declaration) Fetch(ctx context.Context, archive Archive, pins []Pin) (map[string]string, func(), error) {
	var lock sync.Mutex
	archives := map[string]string{}
	var releases []func()
	release := func() {
		for _, release := range releases {
			release()
		}
	}
	roots := []string{declaration.Archive}
	if declaration.Current != "" {
		roots = []string{declaration.Current, declaration.Archive}
	}
	err := acquire.Each(ctx, pins, func(ctx context.Context, pin Pin) error {
		var refused []error
		for _, root := range roots {
			path, done, err := archive.Pinned(ctx, root+"/"+pin.Path, pin.SHA256)
			if err != nil {
				refused = append(refused, err)
				continue
			}
			lock.Lock()
			defer lock.Unlock()
			archives[pin.Name] = path
			releases = append(releases, done)
			return nil
		}
		return fmt.Errorf("package %s: %w", pin.Name, errors.Join(refused...))
	})
	if err != nil {
		release()
		return nil, nil, err
	}
	return archives, release, nil
}
