package cirun

import (
	"context"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"os/exec"
	"slices"
	"strings"
)

// Coverage only describes full checks on a successful protected push.
// Comparing complete trees includes interrupted pushes and the actual
// synthetic merge of a pull request, even after its base has moved.
type Coverage struct {
	Revision string
	Changed  []string
}

type protected struct {
	ID                              int64
	Branch                          string `json:"head_branch"`
	Revision                        string `json:"head_sha"`
	Event, Path, Status, Conclusion string
}

type entry struct{ Path, Mode, Type, SHA string }

// ReadClient restricts authenticated status reads to this repository,
// including redirects. Only the planner and protected publishers use it.
func ReadClient(token string) *http.Client {
	return &http.Client{Transport: coverageTransport{token, http.DefaultTransport}}
}

type coverageTransport struct {
	token string
	base  http.RoundTripper
}

func (c coverageTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	if r.Method != http.MethodGet || r.URL.Scheme != "https" || r.URL.Host != "api.github.com" ||
		!strings.HasPrefix(r.URL.Path, "/repos/"+Repository+"/") {
		return nil, errors.New("unexpected coverage endpoint")
	}
	if c.token != "" {
		r = r.Clone(r.Context())
		r.Header.Set("Authorization", "Bearer "+c.token)
	}
	return c.base.RoundTrip(r)
}

func validSHA(s string) bool {
	_, err := hex.DecodeString(s)
	return len(s) == 40 && err == nil
}

// CheckCoverage uses only the protected repository's workflow history.
// Absence, missing jobs, incomplete trees and API errors require full work.
func CheckCoverage(ctx context.Context, client *http.Client, workspace string) (Coverage, error) {
	var none Coverage
	root := API + "/repos/" + Repository
	var reply struct {
		Runs []protected `json:"workflow_runs"`
	}
	// The status-filtered index can lag a completed push by several
	// minutes. Check the recent push history directly. A long streak of
	// unsuccessful runs falls back to full checks.
	if err := get(ctx, client, root+"/actions/workflows/"+Workflow+"/runs?branch=main&event=push&per_page=25", &reply); err != nil {
		return none, err
	}
	completed := slices.IndexFunc(reply.Runs, func(run protected) bool {
		return run.Status == "completed" && run.Conclusion == "success"
	})
	if completed == -1 {
		return none, errors.New("no successful protected push")
	}
	r := reply.Runs[completed]
	if r.ID <= 0 || !validSHA(r.Revision) || r.Event != "push" || r.Branch != "main" || r.Path != ".github/workflows/"+Workflow {
		return none, errors.New("unverified workflow identity")
	}
	var jobs struct {
		Jobs []struct {
			Name, Status, Conclusion string
			Revision                 string `json:"head_sha"`
			Steps                    []struct{ Name, Conclusion string }
		}
	}
	if err := get(ctx, client, fmt.Sprintf("%s/actions/runs/%d/jobs?per_page=100", root, r.ID), &jobs); err != nil {
		return none, err
	}
	// A job can succeed with a skipped step. Only the full steps can
	// establish coverage, even if a subset ran under the same job name.
	for _, check := range []struct{ job, step string }{
		{"hygiene", "Check the tree's hygiene"},
		{"collider (ubuntu-26.04)", "Test Collider and its launcher"},
		{"collider (xcode-27)", "Test Collider and its launcher"},
		{"collider (windows-2025-vs2026)", "Test Collider and its launcher"},
	} {
		ok := false
		for _, j := range jobs.Jobs {
			if j.Name != check.job || j.Revision != r.Revision || j.Status != "completed" || j.Conclusion != "success" {
				continue
			}
			for _, step := range j.Steps {
				if step.Name == check.step && step.Conclusion == "success" {
					ok = true
				}
			}
		}
		if !ok {
			return none, fmt.Errorf("missing full check in %s", check.job)
		}
	}
	var tree struct {
		Truncated *bool
		Tree      []entry
	}
	if err := get(ctx, client, root+"/git/trees/"+r.Revision+"?recursive=1", &tree); err != nil {
		return none, err
	}
	if tree.Truncated == nil || *tree.Truncated || len(tree.Tree) == 0 {
		return none, errors.New("incomplete protected tree")
	}
	before := map[string]entry{}
	for _, e := range tree.Tree {
		if e.Type == "tree" {
			continue
		}
		if e.Path == "" || !validSHA(e.SHA) || before[e.Path].Path != "" || (e.Type != "blob" && e.Type != "commit") {
			return none, errors.New("invalid protected tree")
		}
		before[e.Path] = e
	}
	cmd := exec.CommandContext(ctx, "git", "ls-tree", "-rz", "HEAD")
	cmd.Dir = workspace
	raw, err := cmd.Output()
	if err != nil {
		return none, err
	}
	result := Coverage{Revision: r.Revision}
	for line := range strings.SplitSeq(strings.TrimSuffix(string(raw), "\x00"), "\x00") {
		meta, path, ok := strings.Cut(line, "\t")
		f := strings.Fields(meta)
		if !ok || len(f) != 3 || !validSHA(f[2]) {
			return none, errors.New("invalid checked out tree")
		}
		was := before[path]
		delete(before, path)
		if was == (entry{path, f[0], f[1], f[2]}) {
			continue
		}
		if path == ".gitattributes" && was.Mode == "100644" && f[0] == was.Mode {
			var blob struct{ Encoding, Content string }
			if err := get(ctx, client, root+"/git/blobs/"+was.SHA, &blob); err != nil {
				return none, err
			}
			old, err := base64.StdEncoding.DecodeString(blob.Content)
			current := exec.CommandContext(ctx, "git", "cat-file", "blob", f[2])
			current.Dir = workspace
			now, readErr := current.Output()
			if err == nil && readErr == nil && blob.Encoding == "base64" && linguistOnly(string(old)) && linguistOnly(string(now)) {
				continue
			}
		}
		result.Changed = append(result.Changed, path)
	}
	for path := range before {
		result.Changed = append(result.Changed, path)
	}
	slices.Sort(result.Changed)
	return result, nil
}

// Ignore only a file made entirely of comments and simple Linguist tags.
// Attributes that can change checkout contents always invalidate coverage.
func linguistOnly(body string) bool {
	for line := range strings.Lines(body) {
		fields := strings.Fields(line)
		if len(fields) == 0 || strings.HasPrefix(fields[0], "#") {
			continue
		}
		if len(fields) != 2 || strings.ContainsAny(fields[0], "\\\"") || strings.HasPrefix(fields[0], "[attr]") ||
			(fields[1] != "linguist-generated" && fields[1] != "linguist-vendored") {
			return false
		}
	}
	return true
}
