package sdkcandidate

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkrepo"
)

// The CLI reads only the package identities from the protected verdict.
// Gate evaluation remains with the signing workflow.
type evidence struct {
	Revision string
	Run      int64
	Attempt  int
	Expires  time.Time
	Verdicts []struct {
		Release, Standing string
		Qualification     *struct {
			Revision, Release string
			Inputs            []struct {
				Task, Key, Product string
				Outputs            map[string]string
			}
		}
	}
}

func (i Index) verify(data []byte, proof string, now time.Time) error {
	var e evidence
	if err := json.Unmarshal(data, &e); err != nil {
		return err
	}
	if i.Event != "push" || proof != i.Proof || e.Revision != i.Revision || e.Run != i.Run || e.Attempt != i.VerdictAttempt || !e.Expires.After(now) {
		return fmt.Errorf("expired or superseded protected candidate")
	}
	if len(e.Verdicts) != len(i.Targets) {
		return fmt.Errorf("missing signed targets")
	}
	for name, t := range i.Targets {
		task := "sdk.package." + name
		matched := false
		for _, v := range e.Verdicts {
			if v.Release != task || v.Standing != t.Standing {
				continue
			}
			if t.Digest == "" {
				matched = v.Qualification == nil
				break
			}
			q := v.Qualification
			if q == nil || q.Revision != i.Revision || q.Release != task {
				break
			}
			for _, in := range q.Inputs {
				if in.Task == task && in.Key == t.Key && in.Product == t.Product && in.Outputs["release"] == t.Digest {
					matched = true
				}
			}
		}
		if !matched {
			return fmt.Errorf("signed %s evidence differs from assembly", name)
		}
	}
	return nil
}

// Authenticate ties the discovery index to its protected workflow proof.
// PR artifacts have no protected authority and require explicit consent.
func (i Index) Authenticate(ctx context.Context) error {
	if err := i.Validate(time.Now()); err != nil {
		return err
	}
	if i.Event == "pull_request" {
		return nil
	}
	repo, err := product.OpenRepository(Registry, nil, nil)
	if err != nil {
		return err
	}
	v, err := product.NewVerifier("")
	if err != nil {
		return err
	}
	data, d, ok, err := v.Candidate(ctx, repo, i.Revision)
	if err != nil {
		return err
	}
	if !ok {
		return fmt.Errorf("missing protected proof for %s", i.Revision)
	}
	return i.verify(data, d.Digest.String(), time.Now())
}

// Fetch retrieves a single platform into a private staging directory.
// A run-local product never enters the shared trusted product cache.
func (g GitHub) Fetch(ctx context.Context, i Index, name, dir string) error {
	if err := i.Authenticate(ctx); err != nil {
		return err
	}
	t := i.Targets[name]
	if t.Digest == "" {
		return fmt.Errorf("candidate lacks %s (%s)", name, t.Standing)
	}
	path := filepath.Join(dir, "sdk.tar")
	if t.Product != "" {
		repo, err := product.OpenRepository(Registry, nil, nil)
		if err != nil {
			return err
		}
		v, err := product.NewVerifier("")
		if err != nil {
			return err
		}
		stored, err := v.Lookup(ctx, repo, t.Key)
		if err != nil {
			return err
		}
		out := stored.Outputs["release"]
		if stored.Manifest.Digest.String() != t.Product || out.Digest.String() != t.Digest {
			return fmt.Errorf("%s package no longer matches verified product", name)
		}
		if err := product.Materialize(ctx, repo, out, path); err != nil {
			return err
		}
	} else {
		a, err := g.find(ctx, i.Run, "product-"+t.Key)
		if err != nil {
			return err
		}
		if a.ID == 0 {
			return fmt.Errorf("missing %s package in PR run %d", name, i.Run)
		}
		file, err := os.CreateTemp(dir, "handoff-*")
		if err != nil {
			return err
		}
		defer os.Remove(file.Name())
		err = g.download(ctx, a, file, 1<<30)
		closed := file.Close()
		if err != nil {
			return err
		}
		if closed != nil {
			return closed
		}
		scratch := filepath.Join(dir, "pr")
		defer os.RemoveAll(scratch)
		h := product.NewHandoff(scratch)
		if err := h.Add(t.Key, file.Name()); err != nil {
			return err
		}
		shared, ok := h.Result(t.Key)
		if !ok || shared.Task != "sdk.package."+name || shared.Outputs["release"].Digest.String() != t.Digest {
			return fmt.Errorf("PR product differs from assembly")
		}
		if err := h.Materialize(ctx, shared.Outputs["release"], path); err != nil {
			return err
		}
	}
	return t.Check(path)
}

// Check revalidates the archive and the descriptor-bound asset set.
func (t Target) Check(path string) error {
	sum, err := sdkformat.SHA256File(path)
	if err != nil {
		return err
	}
	if "sha256:"+sum != t.Digest {
		return fmt.Errorf("corrupt SDK archive %s", path)
	}
	tmp, err := os.MkdirTemp(filepath.Dir(path), "check-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	record, err := sdkrepo.Open(path, filepath.Join(tmp, "sdk"))
	if err != nil {
		return err
	}
	if !slices.Equal(record.Assets, t.Assets) {
		return fmt.Errorf("SDK assets do not match assembly")
	}
	return nil
}
