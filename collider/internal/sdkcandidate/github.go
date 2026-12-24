package sdkcandidate

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// GitHub restricts credential use to the repository's API endpoint.
type GitHub struct {
	Token  string
	Client *http.Client
}

type run struct {
	ID                              int64
	Attempt                         int `json:"run_attempt"`
	Event, Path, Status, Conclusion string
	SHA                             string `json:"head_sha"`
	Branch                          string `json:"head_branch"`
	PRs                             []pull `json:"pull_requests"`
}
type pull struct {
	Number     int
	Head, Base struct{ SHA string }
	Merge      string `json:"merge_commit_sha"`
}
type artifact struct {
	ID           int64
	Name, Digest string
	Expired      bool
}

func (g GitHub) get(ctx context.Context, path string, out io.Writer, limit int64) error {
	req, err := http.NewRequestWithContext(ctx, "GET", "https://api.github.com/repos/"+Repository+"/"+path, nil)
	if err != nil {
		return err
	}
	if g.Token != "" {
		req.Header.Set("Authorization", "Bearer "+g.Token)
	}
	client := http.Client{Timeout: 10 * time.Minute}
	if g.Client != nil {
		client = *g.Client
	}
	client.CheckRedirect = func(r *http.Request, via []*http.Request) error {
		r.Header.Del("Authorization")
		if r.URL.Scheme != "https" || len(via) > 5 {
			return fmt.Errorf("invalid artifact redirect")
		}
		return nil
	}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode == 401 || resp.StatusCode == 403 {
		return fmt.Errorf("GitHub denied access to %s, set GH_TOKEN with Actions read access", path)
	}
	if resp.StatusCode != 200 {
		return fmt.Errorf("GitHub %s: %s", path, resp.Status)
	}
	n, err := io.Copy(out, io.LimitReader(resp.Body, limit+1))
	if n > limit {
		return fmt.Errorf("GitHub %s exceeded size limit", path)
	}
	return err
}
func (g GitHub) read(ctx context.Context, path string, out any) error {
	var buf bytes.Buffer
	if err := g.get(ctx, path, &buf, 16<<20); err != nil {
		return err
	}
	return json.Unmarshal(buf.Bytes(), out)
}
func (g GitHub) find(ctx context.Context, id int64, name string) (artifact, error) {
	var list struct{ Artifacts []artifact }
	if err := g.read(ctx, fmt.Sprintf("actions/runs/%d/artifacts?name=%s", id, url.QueryEscape(name)), &list); err != nil {
		return artifact{}, err
	}
	if len(list.Artifacts) == 0 {
		return artifact{}, nil
	}
	a := list.Artifacts[0]
	if len(list.Artifacts) != 1 || a.ID < 1 || a.Name != name || !digest.MatchString(a.Digest) {
		return artifact{}, fmt.Errorf("ambiguous or invalid %s artifact", name)
	}
	if a.Expired {
		return artifact{}, fmt.Errorf("%s expired", name)
	}
	return a, nil
}
func (g GitHub) download(ctx context.Context, a artifact, w io.Writer, limit int64) error {
	hash := sha256.New()
	if err := g.get(ctx, fmt.Sprintf("actions/artifacts/%d/zip", a.ID), io.MultiWriter(hash, w), limit); err != nil {
		return err
	}
	if fmt.Sprintf("sha256:%x", hash.Sum(nil)) != a.Digest {
		return fmt.Errorf("corrupt GitHub artifact %s", a.Name)
	}
	return nil
}
func (g GitHub) index(ctx context.Context, r run) (Index, bool, error) {
	a, err := g.find(ctx, r.ID, fmt.Sprintf("sdk-candidate-%d", r.Attempt))
	if err != nil || a.ID == 0 {
		return Index{}, false, err
	}
	var b bytes.Buffer
	if err := g.download(ctx, a, &b, 1<<20); err != nil {
		return Index{}, false, err
	}
	z, err := zip.NewReader(bytes.NewReader(b.Bytes()), int64(b.Len()))
	if err != nil || len(z.File) != 1 || z.File[0].Name != "candidate.json" || z.File[0].UncompressedSize64 > 1<<20 {
		return Index{}, false, fmt.Errorf("invalid SDK candidate archive")
	}
	f, err := z.File[0].Open()
	if err != nil {
		return Index{}, false, err
	}
	defer f.Close()
	data, err := io.ReadAll(f)
	if err != nil {
		return Index{}, false, err
	}
	var i Index
	if err := json.Unmarshal(data, &i); err != nil {
		return Index{}, false, err
	}
	if err := i.Validate(time.Now()); err != nil {
		return Index{}, false, err
	}
	// GitHub clears the run's pull_requests list after branch deletion.
	// Recover the association from the retained PR and actual merge parents.
	// Neither a PR number nor a checksum supplied by the PR grants trust.
	if i.Event == "pull_request" && len(r.PRs) == 0 && r.Event == i.Event && r.SHA == i.Head {
		var p pull
		if err := g.read(ctx, fmt.Sprintf("pulls/%d", i.PR), &p); err != nil {
			return Index{}, false, err
		}
		if p.Merge != i.Revision || p.Head.SHA != i.Head || p.Base.SHA != i.Base {
			return Index{}, false, fmt.Errorf("cannot verify historical PR #%d", i.PR)
		}
		r.PRs = []pull{p}
	}
	if err := i.matches(r); err != nil {
		return Index{}, false, err
	}
	if i.Event == "pull_request" {
		var merged struct {
			SHA     string
			Parents []struct{ SHA string }
		}
		if err := g.read(ctx, "commits/"+i.Revision, &merged); err != nil {
			return Index{}, false, err
		}
		if merged.SHA != i.Revision || len(merged.Parents) != 2 || merged.Parents[0].SHA != i.Base || merged.Parents[1].SHA != i.Head {
			return Index{}, false, fmt.Errorf("invalid tested merge for PR #%d", i.PR)
		}
	}
	return i, true, nil
}

func (i Index) matches(r run) error {
	if r.Path != Workflow || r.Status != "completed" || r.Conclusion != "success" && r.Conclusion != "failure" || r.ID != i.Run || r.Attempt != i.Attempt || r.Event != i.Event {
		return fmt.Errorf("candidate belongs to another or incomplete attempt")
	}
	if i.Event == "push" && r.Branch == "main" && r.SHA == i.Revision {
		return nil
	}
	for _, p := range r.PRs {
		if i.Event == "pull_request" && p.Number == i.PR && p.Head.SHA == i.Head && p.Base.SHA == i.Base && r.SHA == i.Head {
			return nil
		}
	}
	return fmt.Errorf("candidate revision or PR does not match its workflow run")
}

var runSelector = regexp.MustCompile("^run:([1-9][0-9]*)/([1-9][0-9]*)$")
var shortSHA = regexp.MustCompile("^[0-9a-f]{7,40}$")

// Resolve returns an immutable attempt. Only main can skip a newer revision
// without retained evidence. A PR must still have its tested head and base.
func (g GitHub) Resolve(ctx context.Context, selector string) (Index, error) {
	if match := runSelector.FindStringSubmatch(selector); match != nil {
		var r run
		if err := g.read(ctx, "actions/runs/"+match[1], &r); err != nil {
			return Index{}, err
		}
		if strconv.Itoa(r.Attempt) != match[2] || strconv.FormatInt(r.ID, 10) != match[1] {
			return Index{}, fmt.Errorf("superseded attempt %s", selector)
		}
		i, ok, err := g.index(ctx, r)
		if err != nil {
			return Index{}, err
		}
		if !ok {
			return Index{}, fmt.Errorf("no retained SDK candidate for %s", selector)
		}
		return i, nil
	}
	query := ""
	var p pull
	switch {
	case selector == "main":
		query = "&branch=main&event=push"
	case strings.HasPrefix(selector, "pr:"):
		n, err := strconv.Atoi(strings.TrimPrefix(selector, "pr:"))
		if err != nil || n < 1 {
			return Index{}, fmt.Errorf("invalid PR number")
		}
		if err := g.read(ctx, fmt.Sprintf("pulls/%d", n), &p); err != nil {
			return Index{}, err
		}
		if !sha.MatchString(p.Head.SHA) || p.Number != n {
			return Index{}, fmt.Errorf("invalid PR head")
		}
		query = "&event=pull_request&head_sha=" + p.Head.SHA
	case shortSHA.MatchString(selector):
		var c struct {
			SHA     string
			Parents []struct{ SHA string }
		}
		if err := g.read(ctx, "commits/"+selector, &c); err != nil {
			return Index{}, err
		}
		if !sha.MatchString(c.SHA) || !strings.HasPrefix(c.SHA, selector) {
			return Index{}, fmt.Errorf("ambiguous commit")
		}
		selector = c.SHA
		query = "&head_sha=" + selector
		if len(c.Parents) == 2 && sha.MatchString(c.Parents[1].SHA) {
			query = ""
		}
	default:
		return Index{}, fmt.Errorf("expected main, commit SHA, pr:NUMBER, run:ID/ATTEMPT or file:PATH")
	}
	var list struct {
		Runs []run `json:"workflow_runs"`
	}
	if err := g.read(ctx, "actions/workflows/ci.yml/runs?per_page=100"+query, &list); err != nil {
		return Index{}, err
	}
	var found Index
	for _, r := range list.Runs {
		if r.Status != "completed" || r.Conclusion != "success" && r.Conclusion != "failure" || r.Event != "pull_request" && r.Event != "push" {
			continue
		}
		if query == "" && r.SHA != selector && r.Event != "pull_request" {
			continue
		}
		i, ok, err := g.index(ctx, r)
		if err != nil {
			return Index{}, err
		}
		if !ok {
			continue
		}
		if selector == "main" {
			if latest := list.Runs[0]; latest.ID != r.ID {
				fmt.Fprintf(os.Stderr, "Newer main run %d at %s is %s %s and has no retained candidate\n", latest.ID, latest.SHA, latest.Status, latest.Conclusion)
			}
			return i, nil
		}
		if p.Number != 0 {
			if i.PR != p.Number {
				continue
			}
			if p.Head.SHA != i.Head || p.Base.SHA != i.Base || p.Merge != i.Revision {
				return Index{}, fmt.Errorf("PR #%d changed since verification", p.Number)
			}
			return i, nil
		}
		if i.Revision != selector && i.Head != selector {
			continue
		}
		if found.Run != 0 && found.Revision != i.Revision {
			return Index{}, fmt.Errorf("ambiguous builds run:%d/%d and run:%d/%d", found.Run, found.Attempt, i.Run, i.Attempt)
		}
		if found.Run == 0 {
			found = i
		}
	}
	if found.Run != 0 {
		return found, nil
	}
	return Index{}, fmt.Errorf("no completed verification with retained SDK evidence for %s", selector)
}

// Environment removes authorization from child processes before any SDK
// manifest or executable can run.
func Environment() GitHub {
	token := os.Getenv("GH_TOKEN")
	if token == "" {
		token = os.Getenv("GITHUB_TOKEN")
	}
	os.Unsetenv("GITHUB_TOKEN")
	os.Unsetenv("GH_TOKEN")
	return GitHub{Token: token}
}
