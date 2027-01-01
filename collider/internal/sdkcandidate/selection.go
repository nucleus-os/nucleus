package sdkcandidate

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkrepo"
)

// Selection freezes a selector. Keep the original spelling for diagnostics.
type Selection struct {
	Selector string `json:"selector"`
	ID       string `json:"id"`
	Local    string `json:"local,omitempty"`
	Index    Index  `json:"index"`
}

func hash(v any) string {
	data, _ := json.Marshal(v)
	return fmt.Sprintf("%x", sha256.Sum256(data))
}

// Select authenticates protected evidence or requires consent tied to an
// immutable PR attempt or the digest of a local archive.
func (g GitHub) Select(ctx context.Context, selector, trust string) (Selection, error) {
	s := Selection{Selector: selector}
	if strings.HasPrefix(selector, "file:") {
		path, err := filepath.Abs(strings.TrimPrefix(selector, "file:"))
		if err != nil {
			return s, err
		}
		sum, err := sdkformat.SHA256File(path)
		if err != nil {
			return s, err
		}
		if trust != "sha256:"+sum {
			return s, fmt.Errorf("local SDK %s requires --trust-sdk sha256:%s", path, sum)
		}
		tmp, err := os.MkdirTemp("", "bitmeadow-local-*")
		if err != nil {
			return s, err
		}
		defer os.RemoveAll(tmp)
		r, err := sdkrepo.Open(path, filepath.Join(tmp, "sdk"))
		if err != nil {
			return s, err
		}
		s.Local = path
		s.Index = Index{Format: Format, Swift: Swift, Event: "local", Assembly: trust, Targets: map[string]Target{}}
		for _, a := range r.Assets {
			s.Index.Targets[strings.ToLower(a.Platform)] = Target{Standing: "local", Digest: trust, Assets: r.Assets}
		}
	} else {
		i, err := g.Resolve(ctx, selector)
		if err != nil {
			return s, err
		}
		if err := i.Authenticate(ctx); err != nil {
			return s, err
		}
		if i.Event == "pull_request" {
			id := fmt.Sprintf("run:%d/%d", i.Run, i.Attempt)
			if trust != id {
				return s, fmt.Errorf("untrusted PR #%d head %s, base %s, merge %s requires --trust-sdk %s", i.PR, i.Head, i.Base, i.Revision, id)
			}
		}
		s.Index = i
	}
	s.ID = hash(s.Index)
	return s, nil
}

func ProjectKey(project string) (string, error) {
	root, err := filepath.Abs(project)
	if err != nil {
		return "", err
	}
	root, err = filepath.EvalSymlinks(root)
	if err != nil {
		return "", err
	}
	if _, err := os.Stat(filepath.Join(root, "Package.swift")); err != nil {
		return "", err
	}
	return hash(root), nil
}

func settings(project string) (string, error) {
	key, err := ProjectKey(project)
	if err != nil {
		return "", err
	}
	root, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(root, "bitmeadow", "sdk", key+".json"), nil
}

func Save(project string, s Selection) error {
	path, err := settings(project)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".selection-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	err = json.NewEncoder(f).Encode(s)
	closed := f.Close()
	if err != nil {
		return err
	}
	if closed != nil {
		return closed
	}
	return os.Rename(f.Name(), path)
}

func Reset(project string) error {
	path, err := settings(project)
	if err != nil {
		return err
	}
	if err := os.Remove(path); !os.IsNotExist(err) {
		return err
	}
	return nil
}

func Load(project string) (Selection, error) {
	var s Selection
	path, err := settings(project)
	if err != nil {
		return s, err
	}
	data, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return s, nil
	}
	if err != nil {
		return s, err
	}
	if err := json.Unmarshal(data, &s); err != nil {
		return s, err
	}
	if s.ID != hash(s.Index) || s.Index.Format != Format || s.Index.Swift != Swift || (s.Local != "") != (s.Index.Event == "local") {
		return Selection{}, fmt.Errorf("invalid SDK selection, run bitmeadow sdk reset")
	}
	return s, nil
}

func (s Selection) cacheEntry(platform string) (cache.Store, string, error) {
	root, err := os.UserCacheDir()
	return cache.At(filepath.Join(root, "bitmeadow", "candidates", "archives")), hash([]string{s.ID, platform, Swift}), err
}

func (t Target) intact(path string) bool {
	sum, err := sdkformat.SHA256File(filepath.Join(path, "sdk.tar"))
	return err == nil && "sha256:"+sum == t.Digest
}

// Cached reports only complete, reverified local targets.
func (s Selection) Cached(ctx context.Context) ([]string, error) {
	result := []string{}
	for platform, t := range s.Index.Targets {
		if t.Digest == "" {
			continue
		}
		store, key, err := s.cacheEntry(platform)
		if err != nil {
			return nil, err
		}
		lease, ok, err := store.Find(ctx, key, t.intact)
		if err != nil {
			return nil, err
		}
		if ok {
			result = append(result, platform)
			lease.Release()
		}
	}
	slices.Sort(result)
	return result, nil
}

// Archive leases a content-checked archive. A verified hit is usable
// offline. Expiration bounds new downloads, including repairs.
func (g GitHub) Archive(ctx context.Context, s Selection, platform string) (cache.Lease, error) {
	t, ok := s.Index.Targets[platform]
	if !ok || t.Digest == "" {
		return cache.Lease{}, fmt.Errorf("SDK %s has no tested %s package (%s)", s.Selector, platform, t.Standing)
	}
	store, key, err := s.cacheEntry(platform)
	if err != nil {
		return cache.Lease{}, err
	}
	lease, err := store.Use(ctx, key, t.intact, func(dir string) error {
		if err := os.MkdirAll(dir, 0700); err != nil {
			return err
		}
		if s.Local == "" {
			if err := s.Index.Validate(time.Now()); err != nil {
				return err
			}
			return g.Fetch(ctx, s.Index, platform, dir)
		}
		f, err := os.Open(s.Local)
		if err != nil {
			return err
		}
		defer f.Close()
		dest := filepath.Join(dir, "sdk.tar")
		out, err := os.Create(dest)
		if err != nil {
			return err
		}
		_, err = io.Copy(out, f)
		closed := out.Close()
		if err != nil {
			return err
		}
		if closed != nil {
			return closed
		}
		return t.Check(dest)
	})
	if err == nil {
		_, _ = cache.Prune(4<<30, store)
	}
	return lease, err
}
