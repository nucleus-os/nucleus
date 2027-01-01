package bitmeadowinstall

import (
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/mod/semver"
)

const releases = "https://github.com/bitmeadowhq/cli/releases/"

func download(ctx context.Context, url, path string, limit int64) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	client := http.Client{CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if req.URL.Scheme != "https" || len(via) >= 10 {
			return fmt.Errorf("unexpected release redirect")
		}
		return nil
	}}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound && strings.HasSuffix(url, "/latest/download/manifest.json") {
		return fmt.Errorf("no stable Bitmeadow CLI manifest available at %s (HTTP 404)", url)
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("download %s: %s", url, resp.Status)
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	n, err := io.Copy(f, io.LimitReader(resp.Body, limit+1))
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if n > limit {
		return fmt.Errorf("release file exceeds %d bytes", limit)
	}
	return closeErr
}

func verifyProvenance(ctx context.Context, manifest, bundle, revision string) error {
	cmd := exec.CommandContext(ctx, "gh", "attestation", "verify", manifest, "--bundle", bundle,
		"--repo", "bitmeadowhq/bitmeadow", "--signer-workflow", "bitmeadowhq/bitmeadow/.github/workflows/cli-candidate.yml",
		"--source-ref", "refs/heads/main", "--source-digest", revision, "--deny-self-hosted-runners")
	cmd.Dir = filepath.Dir(manifest)
	output, err := cmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("CLI provenance verification requires GitHub CLI (gh): %w: %s", err, strings.TrimSpace(string(output)))
	}
	return nil
}

// Update inspects the latest stable release and installs it only when
// newer and requested. A failed verification never falls back to local trust.
func Update(ctx context.Context, dir, current, revision string, check bool) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Minute)
	defer cancel()
	return update(ctx, dir, current, revision, check, releases, verifyProvenance)
}

func update(ctx context.Context, dir, current, revision string, check bool, base string, verify func(context.Context, string, string, string) error) (string, error) {
	temp, err := os.MkdirTemp("", "bitmeadow-update-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(temp)
	path := filepath.Join(temp, "manifest.json")
	bundle := filepath.Join(temp, "provenance.json")
	if err := download(ctx, base+"latest/download/manifest.json", path, 1<<20); err != nil {
		return "", err
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	pin := fmt.Sprintf("%x", sha256.Sum256(data))
	m, a, err := selectArtifact(data, pin)
	if err != nil {
		return "", err
	}
	if semver.Prerelease(m.Version) != "" || len(m.Revision) != 40 || strings.Trim(m.Revision, "0123456789abcdef") != "" {
		return "", fmt.Errorf("expected stable release and full Git revision")
	}
	tagged := base + "download/" + m.Version + "/"
	if err := download(ctx, tagged+"provenance.json", bundle, 4<<20); err != nil {
		return "", err
	}
	if err := verify(ctx, path, bundle, m.Revision); err != nil {
		return "", err
	}
	if check || semver.Compare(m.Version, current) <= 0 {
		return m.Version, nil
	}
	if err := download(ctx, tagged+a.File, filepath.Join(temp, a.File), a.Size); err != nil {
		return "", err
	}
	return Install(ctx, dir, path, pin, current, revision, false)
}
