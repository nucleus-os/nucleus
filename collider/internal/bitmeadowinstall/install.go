// Package bitmeadowinstall installs a CLI from a locally pinned candidate.
package bitmeadowinstall

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"time"

	"golang.org/x/mod/semver"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/filelock"
)

// Artifact identifies a single host executable in a CLI release.
type Artifact struct {
	Target string `json:"target"`
	File   string `json:"file"`
	Size   int64  `json:"size"`
	SHA256 string `json:"sha256"`
}

// Manifest binds all CLI targets to the same version and source revision.
type Manifest struct {
	Version   string     `json:"version"`
	Revision  string     `json:"revision"`
	Artifacts []Artifact `json:"artifacts"`
}

const target = runtime.GOOS + "/" + runtime.GOARCH

func selectArtifact(data []byte, pin string) (Manifest, Artifact, error) {
	var m Manifest
	if fmt.Sprintf("%x", sha256.Sum256(data)) != pin {
		return m, Artifact{}, fmt.Errorf("manifest SHA-256 mismatch")
	}
	if err := json.Unmarshal(data, &m); err != nil {
		return m, Artifact{}, err
	}
	if m.Version == "" || semver.Canonical(m.Version) != m.Version || m.Revision == "" {
		return m, Artifact{}, fmt.Errorf("invalid CLI release identity")
	}
	var selected Artifact
	for _, a := range m.Artifacts {
		if a.Target != target {
			continue
		}
		if selected.Target != "" || !filepath.IsLocal(a.File) || filepath.Base(a.File) != a.File || a.Size <= 0 || a.Size > 1<<30 {
			return m, Artifact{}, fmt.Errorf("invalid or duplicate artifact for %s", target)
		}
		selected = a
	}
	if selected.Target == "" {
		return m, Artifact{}, fmt.Errorf("no CLI for %s", target)
	}
	return m, selected, nil
}

// VerifyIdentity runs the staged host executable before making it available.
func VerifyIdentity(ctx context.Context, path string, m Manifest) error {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	abs, err := filepath.Abs(path)
	if err != nil {
		return err
	}
	cmd := exec.CommandContext(ctx, abs, "--version", "--json")
	cmd.Dir = filepath.Dir(abs)
	data, err := cmd.Output()
	if err != nil {
		return fmt.Errorf("start staged CLI: %w", err)
	}
	var id struct{ Version, Revision, Target string }
	if json.Unmarshal(data, &id) != nil || id.Version != m.Version || id.Revision != m.Revision || id.Target != target {
		return fmt.Errorf("unexpected CLI identity for %s %s", target, m.Version)
	}
	return nil
}

func stage(f *os.File, source string, a Artifact) error {
	src, err := os.Open(source)
	if err != nil {
		return err
	}
	defer src.Close()
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, h), io.LimitReader(src, a.Size+1))
	if err != nil {
		return err
	}
	if n != a.Size || fmt.Sprintf("%x", h.Sum(nil)) != a.SHA256 {
		return fmt.Errorf("CLI size or SHA-256 mismatch")
	}
	if err := f.Chmod(0755); err != nil {
		return err
	}
	if err := f.Sync(); err != nil {
		return err
	}
	return nil
}

// Install verifies a pinned local manifest and activates its executable.
// An empty current version means first install. Updates must run from the
// managed executable and downgrades require an explicit rollback.
func Install(ctx context.Context, dir, path, pin, current, revision string, rollback bool) (string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	m, a, err := selectArtifact(data, pin)
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return "", err
	}
	lock, err := filelock.Open(filepath.Join(dir, ".install.lock"))
	if err != nil {
		return "", err
	}
	defer lock.Close()
	if err := filelock.Try(lock, filelock.Exclusive); err != nil {
		return "", err
	}
	suffix := ""
	if runtime.GOOS == "windows" {
		suffix = ".exe"
	}
	dest := filepath.Join(dir, "bitmeadow"+suffix)
	if current != "" {
		exe, err := os.Executable()
		if err != nil {
			return "", err
		}
		running, err := os.Stat(exe)
		if err != nil {
			return "", err
		}
		installed, err := os.Lstat(dest)
		if err != nil || !os.SameFile(running, installed) {
			return "", fmt.Errorf("run update from %s", dest)
		}
		if err := VerifyIdentity(ctx, dest, Manifest{Version: current, Revision: revision}); err != nil {
			return "", err
		}
		order := semver.Compare(m.Version, current)
		if order == 0 || (order < 0) != rollback {
			return "", fmt.Errorf("cannot change %s to %s: update requires a newer version and --rollback requires an older one", current, m.Version)
		}
	} else if _, err := os.Lstat(dest); !os.IsNotExist(err) {
		return "", fmt.Errorf("refusing to overwrite %s; use bitmeadow update", dest)
	}
	f, err := os.CreateTemp(dir, ".stage-*"+suffix)
	if err != nil {
		return "", err
	}
	defer os.Remove(f.Name())
	stageErr := stage(f, filepath.Join(filepath.Dir(path), a.File), a)
	closeErr := f.Close()
	if stageErr != nil {
		return "", stageErr
	}
	if closeErr != nil {
		return "", closeErr
	}
	if err := VerifyIdentity(ctx, f.Name(), m); err != nil {
		return "", err
	}
	if err := ctx.Err(); err != nil {
		return "", err
	}
	if current == "" {
		err = os.Link(f.Name(), dest)
	} else {
		err = replace(f.Name(), dest)
	}
	if err != nil {
		return "", err
	}
	return m.Version, nil
}
