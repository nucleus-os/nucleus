package product

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"

	digest "github.com/opencontainers/go-digest"
	"github.com/sigstore/rekor/pkg/client"
	"github.com/sigstore/rekor/pkg/generated/client/entries"
	"github.com/sigstore/sigstore-go/pkg/root"
	"github.com/sigstore/sigstore-go/pkg/sign"
	"github.com/sigstore/sigstore-go/pkg/util"
	"google.golang.org/protobuf/encoding/protojson"
	"oras.land/oras-go/v2/registry/remote"
)

// Signer produces proofs before publishing task tags. A proof is an
// in-toto statement naming the product, with the job's
// SLSA build provenance, signed with an ephemeral key certified by Fulcio for
// the job's GitHub OIDC identity, logged in Rekor, and timestamped by the
// signing configuration's timestamp authorities: what Verifier accepts.
// Sigstore's signing configuration chooses the services, so signing follows
// it from Rekor v1 to v2, whose entries carry no time of their own and rely
// on the authority's timestamp.
type Signer struct {
	proofs     proofQueue
	fulcio     root.Service
	rekor      []root.Service
	timestamps []root.Service
	trusted    root.TrustedMaterial
	job        job
	// accepts checks a proof the signer made as its reader will: a proof the
	// store would reject is never written.
	accepts func(proof []byte, subject digest.Digest) error
}

// job is the hosted run the provenance describes, from its environment.
type job struct {
	server, repository, repositoryID, ownerID, sha, ref, workflowRef string
	event, runID, attempt, runner, tokenURL, token                   string
}

// NewSigner prepares signing in a GitHub Actions job that may request an
// OIDC token, whose proofs verifier must accept as the verification
// workflow's on protected main. The job requests its OIDC token with token,
// which the runner gives it as ACTIONS_ID_TOKEN_REQUEST_TOKEN.
func NewSigner(verifier *Verifier, token string) (*Signer, error) {
	return newSigner(verifier.checkBundle, token)
}

// NewQualificationSigner prepares signing in a job of the qualification
// workflow, whose proofs verifier must accept as the qualification's on
// protected main. A qualification signs the reproductions it made, what it
// qualified and its attempt's closed inventory, and no product.
func NewQualificationSigner(verifier *Verifier, token string) (*Signer, error) {
	return newSigner(verifier.checkQualificationBundle, token)
}

// NewSweepSigner prepares signing in a job of the sweep workflow, whose
// proofs verifier must accept as the sweep's on protected main. The sweep
// signs the inventory of what it rebuilt and nothing a build reuses.
func NewSweepSigner(verifier *Verifier, token string) (*Signer, error) {
	return newSigner(verifier.checkSweepBundle, token)
}

// NewDeliverySigner prepares signing in a job of the delivery workflow, whose
// proofs verifier must accept as the delivery's on protected main. A delivery
// signs the publication and promotion of what protected main qualified, and no
// product or qualification.
func NewDeliverySigner(verifier *Verifier, token string) (*Signer, error) {
	return newSigner(verifier.checkDeliveryBundle, token)
}

func newSigner(accepts func(proof []byte, subject digest.Digest) error, token string) (*Signer, error) {
	environment := func(name string) string { return os.Getenv(name) }
	current := job{
		server: environment("GITHUB_SERVER_URL"), repository: environment("GITHUB_REPOSITORY"),
		repositoryID: environment("GITHUB_REPOSITORY_ID"), ownerID: environment("GITHUB_REPOSITORY_OWNER_ID"),
		sha: environment("GITHUB_SHA"), ref: environment("GITHUB_REF"), workflowRef: environment("GITHUB_WORKFLOW_REF"),
		event: environment("GITHUB_EVENT_NAME"), runID: environment("GITHUB_RUN_ID"), attempt: environment("GITHUB_RUN_ATTEMPT"),
		runner:   environment("RUNNER_ENVIRONMENT"),
		tokenURL: environment("ACTIONS_ID_TOKEN_REQUEST_URL"), token: token,
	}
	if current.tokenURL == "" || current.token == "" || current.workflowRef == "" {
		return nil, fmt.Errorf("publishing signs with the job's OIDC identity: run it in a GitHub Actions job with id-token: write")
	}
	config, err := root.FetchSigningConfig()
	if err != nil {
		return nil, fmt.Errorf("fetch the Sigstore signing configuration: %w", err)
	}
	trusted, err := root.FetchTrustedRoot()
	if err != nil {
		return nil, fmt.Errorf("fetch the Sigstore trusted root: %w", err)
	}
	now := time.Now()
	fulcio, err := root.SelectService(config.FulcioCertificateAuthorityURLs(), sign.FulcioAPIVersions, now)
	if err != nil {
		return nil, err
	}
	rekor, err := root.SelectServices(config.RekorLogURLs(), config.RekorLogURLsConfig(), sign.RekorAPIVersions, now)
	if err != nil {
		return nil, err
	}
	timestamps, err := root.SelectServices(config.TimestampAuthorityURLs(), config.TimestampAuthorityURLsConfig(), sign.TimestampAuthorityAPIVersions, now)
	if err != nil {
		return nil, err
	}
	return &Signer{
		fulcio: fulcio, rekor: rekor, timestamps: timestamps, trusted: trusted, job: current, accepts: accepts,
	}, nil
}

// signingRetries is how many times Fulcio, Rekor, and timestamp requests retry a server
// error, with the clients' exponential backoff capped at 30 seconds: about two
// minutes, which outlasts the transparency log's brief outages that a job
// otherwise fails on. signingTimeout bounds each request with its retries, so
// it leaves the whole backoff room to run.
const (
	signingRetries = 8
	signingTimeout = 5 * time.Minute
)

// Rekor v1 can report a conflict after accepting an earlier attempt.
// sigstore-go applies RekorOptions.Timeout to creation but leaves the
// follow-up GET at the generated client's 30s default. Give that read
// the same retry budget. The transport owns backoff for both operations.
type rekorV1Client struct {
	sign.RekorClient
}

func (c rekorV1Client) GetLogEntryByUUIDContext(ctx context.Context, params *entries.GetLogEntryByUUIDParams, opts ...entries.ClientOption) (*entries.GetLogEntryByUUIDOK, error) {
	params.SetTimeout(signingTimeout)
	return c.RekorClient.GetLogEntryByUUIDContext(ctx, params, opts...)
}

func transparencyLog(service root.Service) (*sign.Rekor, error) {
	options := &sign.RekorOptions{
		BaseURL: service.URL, Version: service.MajorAPIVersion,
		Timeout: signingTimeout, Retries: signingRetries,
	}
	if options.Version == 1 {
		log, err := client.GetRekorClient(service.URL,
			client.WithUserAgent(util.ConstructUserAgent()), client.WithRetryCount(signingRetries))
		if err != nil {
			return nil, fmt.Errorf("configure Rekor: %w", err)
		}
		options.Client = rekorV1Client{log.Entries}
	}
	return sign.NewRekor(options), nil
}

// Sign batches only tasks whose prerequisites have settled.
func (signer *Signer) Sign(ctx context.Context, repository *remote.Repository, name string, subject digest.Digest) ([]byte, error) {
	return signer.proofs.stage(ctx, repository, proofSubject{name, subject}, signer.sign)
}

func (signer *Signer) sign(ctx context.Context, _ *remote.Repository, subjects []proofSubject) ([]byte, error) {
	statement, err := signer.statement(subjects)
	if err != nil {
		return []byte{}, err
	}
	token, err := signer.idToken(ctx)
	if err != nil {
		return []byte{}, err
	}
	keypair, err := sign.NewEphemeralKeypair(nil)
	if err != nil {
		return []byte{}, err
	}
	options := sign.BundleOptions{
		Context:                    ctx,
		CertificateProvider:        sign.NewFulcio(&sign.FulcioOptions{BaseURL: signer.fulcio.URL, Timeout: signingTimeout, Retries: signingRetries}),
		CertificateProviderOptions: &sign.CertificateProviderOptions{IDToken: token},
		TrustedRoot:                signer.trusted,
	}
	for _, service := range signer.timestamps {
		options.TimestampAuthorities = append(options.TimestampAuthorities, sign.NewTimestampAuthority(&sign.TimestampAuthorityOptions{
			URL: service.URL, Timeout: signingTimeout, Retries: signingRetries,
		}))
	}
	for _, service := range signer.rekor {
		log, err := transparencyLog(service)
		if err != nil {
			return []byte{}, err
		}
		options.TransparencyLogs = append(options.TransparencyLogs, log)
	}
	signed, err := sign.Bundle(&sign.DSSEData{Data: statement, PayloadType: "application/vnd.in-toto+json"}, keypair, options)
	if err != nil {
		return []byte{}, fmt.Errorf("sign provenance: %w", err)
	}
	data, err := protojson.Marshal(signed)
	if err != nil {
		return nil, err
	}
	for _, subject := range subjects {
		if err := signer.accepts(data, subject.digest); err != nil {
			return nil, fmt.Errorf("verify the proof of %s: %w", subject.name, err)
		}
	}
	return data, nil
}

// statement is the in-toto statement of the manifests' build provenance, in
// the shape GitHub's own attestations give a workflow build.
func (signer *Signer) statement(subjects []proofSubject) ([]byte, error) {
	named := make([]map[string]any, len(subjects))
	for i, subject := range subjects {
		named[i] = map[string]any{"name": subject.name, "digest": map[string]string{"sha256": subject.digest.Encoded()}}
	}
	current := signer.job
	repositoryURL := current.server + "/" + current.repository
	_, workflow, _ := strings.Cut(current.workflowRef, current.repository+"/")
	workflow, _, _ = strings.Cut(workflow, "@")
	return json.Marshal(map[string]any{
		"_type":         "https://in-toto.io/Statement/v1",
		"subject":       named,
		"predicateType": "https://slsa.dev/provenance/v1",
		"predicate": map[string]any{
			"buildDefinition": map[string]any{
				"buildType": "https://actions.github.io/buildtypes/workflow/v1",
				"externalParameters": map[string]any{
					"workflow": map[string]string{"ref": current.ref, "repository": repositoryURL, "path": workflow},
				},
				"internalParameters": map[string]any{
					"github": map[string]string{
						"event_name": current.event, "repository_id": current.repositoryID,
						"repository_owner_id": current.ownerID, "runner_environment": current.runner,
					},
				},
				"resolvedDependencies": []map[string]any{{
					"uri":    "git+" + repositoryURL + "@" + current.ref,
					"digest": map[string]string{"gitCommit": current.sha},
				}},
			},
			"runDetails": map[string]any{
				"builder": map[string]string{"id": current.server + "/" + current.workflowRef},
				"metadata": map[string]string{
					"invocationId": repositoryURL + "/actions/runs/" + current.runID + "/attempts/" + current.attempt,
				},
			},
		},
	})
}

// idToken requests a fresh OIDC token for Sigstore; each lasts minutes. The
// token service's 5xx and 429 responses and dropped connections are
// retried as the registry's are.
func (signer *Signer) idToken(ctx context.Context) (string, error) {
	var token string
	err := whileTransient(ctx, func() error {
		var err error
		token, err = signer.requestIDToken(ctx)
		return err
	})
	return token, err
}

func (signer *Signer) requestIDToken(ctx context.Context) (string, error) {
	address, err := url.Parse(signer.job.tokenURL)
	if err != nil {
		return "", err
	}
	query := address.Query()
	query.Set("audience", "sigstore")
	address.RawQuery = query.Encode()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address.String(), nil)
	if err != nil {
		return "", err
	}
	request.Header.Set("Authorization", "Bearer "+signer.job.token)
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		return "", fmt.Errorf("request the job's OIDC token: %w", err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(io.LimitReader(response.Body, 1<<20))
	if err != nil {
		return "", err
	}
	if response.StatusCode != http.StatusOK {
		return "", &statusError{action: "request the job's OIDC token", status: response.Status, code: response.StatusCode}
	}
	var token struct {
		Value string `json:"value"`
	}
	if err := json.Unmarshal(body, &token); err != nil || token.Value == "" {
		return "", fmt.Errorf("the job's OIDC token response holds no token")
	}
	return token.Value, nil
}
