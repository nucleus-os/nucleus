// Package runstore keeps files as artifacts of the GitHub Actions run a job
// belongs to, through the results service the artifact actions use, so the
// jobs of a run that cannot publish exchange what they build while the run
// is in progress.
package runstore

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Store is the artifact store of one job's run.
type Store struct {
	service, token string
	run, job       string
	client         *http.Client
}

// FromJob opens the store of the running job, from its runtime token and the
// service URL in the environment. The runner gives both to actions, and the
// workflow exports them to the job's steps as ACTIONS_RUNTIME_TOKEN and
// ACTIONS_RESULTS_URL.
func FromJob(token string) (*Store, error) {
	service := os.Getenv("ACTIONS_RESULTS_URL")
	if token == "" || service == "" {
		return nil, errors.New("run artifacts need ACTIONS_RUNTIME_TOKEN and ACTIONS_RESULTS_URL in the job's environment")
	}
	return New(service, token, http.DefaultClient)
}

// New opens the store service serves to the job token belongs to.
func New(service, token string, client *http.Client) (*Store, error) {
	run, job, err := backendIDs(token)
	if err != nil {
		return nil, err
	}
	return &Store{service: strings.TrimSuffix(service, "/"), token: token, run: run, job: job, client: client}, nil
}

// backendIDs reads the run and job the token's Actions.Results scope names.
func backendIDs(token string) (string, string, error) {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return "", "", errors.New("the runtime token is not a JWT")
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return "", "", fmt.Errorf("decode the runtime token: %w", err)
	}
	var claims struct {
		Scope string `json:"scp"`
	}
	if err := json.Unmarshal(payload, &claims); err != nil {
		return "", "", fmt.Errorf("decode the runtime token: %w", err)
	}
	for _, scope := range strings.Fields(claims.Scope) {
		fields := strings.Split(scope, ":")
		if len(fields) == 3 && fields[0] == "Actions.Results" && fields[1] != "" && fields[2] != "" {
			return fields[1], fields[2], nil
		}
	}
	return "", "", errors.New("the runtime token grants no Actions.Results scope")
}

func (store *Store) call(ctx context.Context, method string, request, response any) error {
	body, err := json.Marshal(request)
	if err != nil {
		return err
	}
	address := store.service + "/twirp/github.actions.results.api.v1.ArtifactService/" + method
	httpRequest, err := http.NewRequestWithContext(ctx, http.MethodPost, address, bytes.NewReader(body))
	if err != nil {
		return err
	}
	httpRequest.Header.Set("Content-Type", "application/json")
	httpRequest.Header.Set("Authorization", "Bearer "+store.token)
	reply, err := store.client.Do(httpRequest)
	if err != nil {
		return fmt.Errorf("%s: %w", method, err)
	}
	defer reply.Body.Close()
	data, err := io.ReadAll(io.LimitReader(reply.Body, 1<<20))
	if err != nil {
		return err
	}
	if reply.StatusCode != http.StatusOK {
		return fmt.Errorf("%s: %s: %s", method, reply.Status, strings.TrimSpace(string(data)))
	}
	return json.Unmarshal(data, response)
}

// The run's artifact names are unique; ids are the job's.
type ids struct {
	Run string `json:"workflow_run_backend_id"`
	Job string `json:"workflow_job_run_backend_id"`
}

type listed struct {
	ids
	Name    string    `json:"name"`
	Created time.Time `json:"created_at"`
}

// Put stores the file at path as the run's artifact name. A name the run
// already holds keeps its first file: a store's names are content keys.
func (store *Store) Put(ctx context.Context, name, path string) error {
	if _, found, err := store.find(ctx, name); err != nil || found {
		return err
	}
	var created struct {
		OK  bool   `json:"ok"`
		URL string `json:"signed_upload_url"`
	}
	err := store.call(ctx, "CreateArtifact", map[string]any{
		"workflow_run_backend_id": store.run, "workflow_job_run_backend_id": store.job, "name": name, "version": 4,
	}, &created)
	if err != nil || !created.OK {
		// Another job of the run may have stored it first.
		if _, found, findErr := store.find(ctx, name); findErr == nil && found {
			return nil
		}
		return fmt.Errorf("create artifact %s: %v", name, err)
	}
	size, sum, err := upload(ctx, store.client, created.URL, path)
	if err != nil {
		return fmt.Errorf("upload artifact %s: %w", name, err)
	}
	var finalized struct {
		OK bool `json:"ok"`
	}
	err = store.call(ctx, "FinalizeArtifact", map[string]any{
		"workflow_run_backend_id": store.run, "workflow_job_run_backend_id": store.job, "name": name,
		"size": strconv.FormatInt(size, 10), "hash": "sha256:" + sum,
	}, &finalized)
	if err == nil && !finalized.OK {
		err = errors.New("the service did not finalize it")
	}
	if err != nil {
		return fmt.Errorf("finalize artifact %s: %w", name, err)
	}
	return nil
}

// Get writes the run's artifact name to destination, if the run holds it.
func (store *Store) Get(ctx context.Context, name, destination string) (bool, error) {
	artifact, found, err := store.find(ctx, name)
	if err != nil || !found {
		return false, err
	}
	var signed struct {
		URL string `json:"signed_url"`
	}
	if err := store.call(ctx, "GetSignedArtifactURL", map[string]any{
		"workflow_run_backend_id": artifact.Run, "workflow_job_run_backend_id": artifact.Job, "name": name,
	}, &signed); err != nil {
		return false, err
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, signed.URL, nil)
	if err != nil {
		return false, err
	}
	reply, err := store.client.Do(request)
	if err != nil {
		return false, fmt.Errorf("download artifact %s: %w", name, err)
	}
	defer reply.Body.Close()
	if reply.StatusCode != http.StatusOK {
		return false, fmt.Errorf("download artifact %s: %s", name, reply.Status)
	}
	file, err := os.Create(destination)
	if err != nil {
		return false, err
	}
	_, err = io.Copy(file, reply.Body)
	return true, errors.Join(err, file.Close())
}

func (store *Store) find(ctx context.Context, name string) (listed, bool, error) {
	var reply struct {
		Artifacts []listed `json:"artifacts"`
	}
	if err := store.call(ctx, "ListArtifacts", map[string]any{
		"workflow_run_backend_id": store.run, "workflow_job_run_backend_id": store.job, "name_filter": name,
	}, &reply); err != nil {
		return listed{}, false, err
	}
	matching := slices.DeleteFunc(reply.Artifacts, func(artifact listed) bool { return artifact.Name != name })
	if len(matching) == 0 {
		return listed{}, false, nil
	}
	slices.SortFunc(matching, func(a, b listed) int { return a.Created.Compare(b.Created) })
	return matching[0], true, nil
}

// blockSize bounds one block of an upload.
const blockSize = 64 << 20

// upload writes the file to the signed blob URL in blocks and commits them,
// returning its size and SHA-256.
func upload(ctx context.Context, client *http.Client, signed, path string) (int64, string, error) {
	file, err := os.Open(path)
	if err != nil {
		return 0, "", err
	}
	defer file.Close()
	hash := sha256.New()
	var blocks []string
	var size int64
	buffer := make([]byte, blockSize)
	for index := 0; ; index++ {
		count, readErr := io.ReadFull(file, buffer)
		if count > 0 {
			id := base64.StdEncoding.EncodeToString(fmt.Appendf(nil, "block-%08d", index))
			if err := put(ctx, client, signed+"&comp=block&blockid="+urlEscape(id), buffer[:count], nil); err != nil {
				return 0, "", err
			}
			hash.Write(buffer[:count])
			size += int64(count)
			blocks = append(blocks, id)
		}
		if errors.Is(readErr, io.EOF) || errors.Is(readErr, io.ErrUnexpectedEOF) {
			break
		}
		if readErr != nil {
			return 0, "", readErr
		}
	}
	var list strings.Builder
	list.WriteString(`<?xml version="1.0" encoding="utf-8"?><BlockList>`)
	for _, id := range blocks {
		list.WriteString("<Latest>" + id + "</Latest>")
	}
	list.WriteString("</BlockList>")
	if err := put(ctx, client, signed+"&comp=blocklist", []byte(list.String()), map[string]string{"Content-Type": "application/xml"}); err != nil {
		return 0, "", err
	}
	return size, hex.EncodeToString(hash.Sum(nil)), nil
}

func put(ctx context.Context, client *http.Client, address string, body []byte, headers map[string]string) error {
	request, err := http.NewRequestWithContext(ctx, http.MethodPut, address, bytes.NewReader(body))
	if err != nil {
		return err
	}
	request.ContentLength = int64(len(body))
	for name, value := range headers {
		request.Header.Set(name, value)
	}
	reply, err := client.Do(request)
	if err != nil {
		return err
	}
	defer reply.Body.Close()
	if reply.StatusCode != http.StatusCreated && reply.StatusCode != http.StatusOK {
		detail, _ := io.ReadAll(io.LimitReader(reply.Body, 4096))
		return fmt.Errorf("%s: %s", reply.Status, strings.TrimSpace(string(detail)))
	}
	return nil
}

func urlEscape(value string) string {
	return strings.NewReplacer("+", "%2B", "/", "%2F", "=", "%3D").Replace(value)
}
