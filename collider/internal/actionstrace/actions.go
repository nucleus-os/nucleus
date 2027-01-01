// Package actionstrace reads diagnostic traces. It has no product-store
// credentials or authority to select builds or certify revisions.
package actionstrace

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os/exec"
	"path"
	"regexp"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

var runURL = regexp.MustCompile(`^https://github\.com/([a-zA-Z0-9_-]+/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*)/actions/runs/([1-9][0-9]*)(?:/attempts/([1-9][0-9]*))?/?$`)

type source struct {
	client      *http.Client
	base, token string
}

type artifact struct {
	ID           int64
	Name, Digest string
	Expired      bool
}

const (
	maxArchive = 64 << 20
	maxTraces  = 128 << 20
)

// Load accepts only explicit run URLs. The repository never comes from
// checkout configuration, the artifact or an API-provided download URL. It
// presents token to GitHub, or an existing gh login when token is empty.
func Load(ctx context.Context, address, jobPattern, token string) (*Attempt, error) {
	parts := runURL.FindStringSubmatch(address)
	if parts == nil {
		return nil, fmt.Errorf("expected https://github.com/OWNER/REPO/actions/runs/ID with optional /attempts/N")
	}
	if _, err := path.Match(jobPattern, ""); err != nil {
		return nil, err
	}
	s := source{newClient(), "https://api.github.com/repos/" + parts[1] + "/actions/", credential(ctx, token)}
	return s.load(ctx, parts[1], parts[2], parts[3], jobPattern)
}

func newClient() *http.Client {
	return &http.Client{Timeout: 60 * time.Second, CheckRedirect: followDownload}
}

// credential is the token a reading presents to GitHub, or none: the
// caller's, which Collider takes from GH_TOKEN and then GITHUB_TOKEN, then an
// existing gh login.
func credential(ctx context.Context, token string) string {
	if token == "" {
		// Use an existing interactive login as an optional credential store.
		// The CLI never lists, downloads or processes runs.
		if data, err := exec.CommandContext(ctx, "gh", "auth", "token", "--hostname", "github.com").Output(); err == nil {
			token = strings.TrimSpace(string(data))
		}
	}
	return token
}

func followDownload(req *http.Request, via []*http.Request) error {
	if len(via) > 3 || req.URL.Scheme != "https" || req.URL.User != nil {
		return http.ErrUseLastResponse
	}
	req.Header.Del("Authorization")
	return nil
}

func (s source) get(ctx context.Context, suffix string, limit int64) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, s.base+suffix, nil)
	if err != nil {
		return nil, err
	}
	if s.token != "" {
		req.Header.Set("Authorization", "Bearer "+s.token)
	}
	resp, err := s.client.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		// Redirect URLs can include temporary download credentials.
		return nil, fmt.Errorf("GitHub request for %s failed", suffix)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("GitHub %s returned HTTP %d (check Actions read access with GH_TOKEN or GITHUB_TOKEN, artifact retention, or use a local run directory)", suffix, resp.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("GitHub %s exceeds size limit", suffix)
	}
	return data, nil
}

func (s source) load(ctx context.Context, repo, id, attempt, pattern string) (*Attempt, error) {
	suffix := "runs/" + id
	if attempt != "" {
		suffix += "/attempts/" + attempt
	}
	data, err := s.get(ctx, suffix, 4<<20)
	if err != nil {
		return nil, err
	}
	var info Attempt
	if json.Unmarshal(data, &info) != nil || info.Number < 1 || fmt.Sprint(info.ID) != id || attempt != "" && attempt != fmt.Sprint(info.Number) {
		return nil, fmt.Errorf("unexpected workflow run or attempt")
	}
	info.Repository = repo
	attempt = fmt.Sprint(info.Number)
	prefix := fmt.Sprintf("runs/%s/attempts/%s/jobs", id, attempt)
	for page := 1; ; page++ {
		if page > 10 {
			return nil, fmt.Errorf("too many jobs")
		}
		data, err := s.get(ctx, fmt.Sprintf("%s?per_page=100&page=%d", prefix, page), 16<<20)
		if err != nil {
			return nil, err
		}
		var response struct{ Jobs []Job }
		if err := json.Unmarshal(data, &response); err != nil {
			return nil, err
		}
		for _, job := range response.Jobs {
			if match, _ := path.Match(pattern, job.Name); pattern == "*" || match {
				info.Jobs = append(info.Jobs, job)
			}
		}
		if len(response.Jobs) < 100 {
			break
		}
	}
	var runs []trace.Run
	remaining := int64(maxTraces)
	seen := map[string]bool{}
	for page := 1; ; page++ {
		if page > 10 {
			return nil, fmt.Errorf("too many run artifacts")
		}
		data, err := s.get(ctx, fmt.Sprintf("runs/%s/artifacts?per_page=100&page=%d", id, page), 4<<20)
		if err != nil {
			return nil, err
		}
		var listing struct{ Artifacts []artifact }
		if err := json.Unmarshal(data, &listing); err != nil {
			return nil, err
		}
		for _, a := range listing.Artifacts {
			job, ok := strings.CutPrefix(a.Name, "collider-runs-")
			if !ok {
				continue
			}
			if match, _ := path.Match(pattern, job); pattern != "*" && !match {
				continue
			}
			if a.Expired {
				return nil, fmt.Errorf("expired artifact %q", a.Name)
			}
			data, err := s.get(ctx, fmt.Sprintf("artifacts/%d/zip", a.ID), maxArchive)
			if err != nil {
				return nil, err
			}
			if a.Digest != "" && a.Digest != fmt.Sprintf("sha256:%x", sha256.Sum256(data)) {
				return nil, fmt.Errorf("artifact %d digest mismatch", a.ID)
			}
			archive, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
			if err != nil {
				return nil, err
			}
			for _, f := range archive.File {
				if path.Base(f.Name) != trace.File {
					continue
				}
				run, err := readTrace(f, &remaining)
				if err != nil {
					return nil, fmt.Errorf("artifact %d: %w", a.ID, err)
				}
				if run.Header.Attempt != id+"-"+attempt {
					continue
				}
				if run.Header.Job != job || seen[run.Header.ID] {
					return nil, fmt.Errorf("unexpected job or duplicate run in artifact %d", a.ID)
				}
				seen[run.Header.ID] = true
				runs = append(runs, run)
			}
		}
		if len(listing.Artifacts) < 100 {
			break
		}
	}
	if len(runs) == 0 && len(info.Jobs) == 0 {
		return nil, fmt.Errorf("no jobs or Collider traces match %q", pattern)
	}
	info.Runs = runs
	return &info, nil
}

func readTrace(f *zip.File, remaining *int64) (trace.Run, error) {
	if !fs.ValidPath(f.Name) || !f.Mode().IsRegular() || f.UncompressedSize64 > uint64(*remaining) {
		return trace.Run{}, fmt.Errorf("invalid or oversized trace entry")
	}
	reader, err := f.Open()
	if err != nil {
		return trace.Run{}, err
	}
	defer reader.Close()
	*remaining -= int64(f.UncompressedSize64)
	run, err := trace.Decode(reader)
	if err != nil {
		return trace.Run{}, err
	}
	if run.Header.ID != path.Dir(f.Name) || run.Header.ID == "." || run.Header.Started.IsZero() {
		return trace.Run{}, fmt.Errorf("invalid trace header")
	}
	return run, nil
}
