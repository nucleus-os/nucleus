package environment

import (
	"context"
	"fmt"
	"io"
	"net/http"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
)

// signedLimit bounds a suite's signed index, which nothing pins before its
// signature is checked. Ubuntu's are a seventh of a megabyte.
const signedLimit = 16 << 20

// Network reads an archive over HTTPS, keeping pinned files in the account
// cache's downloads.
type Network struct{}

func (Network) Signed(ctx context.Context, url string) ([]byte, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("download %s: %s", url, response.Status)
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, signedLimit+1))
	if err != nil {
		return nil, err
	}
	if len(data) > signedLimit {
		return nil, fmt.Errorf("download %s: more than %d bytes", url, signedLimit)
	}
	return data, nil
}

func (Network) Pinned(ctx context.Context, url, sha256 string) (string, func(), error) {
	lease, err := acquire.Fetch(ctx, url, sha256)
	if err != nil {
		return "", nil, err
	}
	return lease.Path, lease.Release, nil
}

// Fetch leases the verified archive of every pinned package of a tree from
// the declared archive and returns each by package name. The caller
// releases them once the tree is assembled.
func (declaration Declaration) Fetch(ctx context.Context, archive Archive, pins []Pin) (map[string]string, func(), error) {
	archives := map[string]string{}
	var releases []func()
	release := func() {
		for _, release := range releases {
			release()
		}
	}
	for _, pin := range pins {
		path, done, err := archive.Pinned(ctx, declaration.Archive+"/"+pin.Path, pin.SHA256)
		if err != nil {
			release()
			return nil, nil, fmt.Errorf("package %s: %w", pin.Name, err)
		}
		archives[pin.Name] = path
		releases = append(releases, done)
	}
	return archives, release, nil
}
