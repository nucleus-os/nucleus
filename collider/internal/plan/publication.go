package plan

import (
	"context"
	"fmt"

	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/trace"
	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
)

// The same target receives the blobs, proofs, tags and failure records.
type publisher struct {
	target oras.Target
	proven func(context.Context, digest.Digest) (bool, error)
	prove  func(context.Context, string, digest.Digest) error
}

func protectedPublisher(options Options) publisher {
	return publisher{
		target: options.Repository,
		proven: func(ctx context.Context, subject digest.Digest) (bool, error) {
			return options.Signer.Proven(ctx, options.Repository, subject)
		},
		prove: func(ctx context.Context, key string, subject digest.Digest) error {
			reference := options.Repository.Reference
			name := reference.Registry + "/" + reference.Repository + ":sha256-" + key
			return options.Signer.Prove(ctx, options.Repository, name, subject)
		},
	}
}

// commit runs in the task's own goroutine after its verified outputs
// become usable in this session. A hit also waits for its needs: a hit
// between two misses cannot break the chain of publication obligations.
func (p *planner) commit(ctx context.Context, t task.Task, result *Result, done map[string]chan struct{}) error {
	var staged *product.Staged
	if result.State == StateExecuted {
		outputs := make(map[string]product.Output, len(result.Outputs))
		p.mu.Lock()
		for slot, sum := range result.Outputs {
			outputs[slot] = product.Output{
				Path: p.local[t.Name][slot], MediaType: "application/octet-stream", Digest: digest.Digest(sum),
			}
		}
		p.mu.Unlock()
		upload := p.begin(t.Name, trace.SpanUpload, trace.Event{})
		counted, requests := product.MeasureRequests(ctx)
		var err error
		staged, err = product.Stage(counted, p.publisher.target, result.Key, outputs)
		result.Timing.UploadSeconds = upload.end(ctx, err, requestCosts(requests))
		if err != nil {
			return fmt.Errorf("stage publication: %w", err)
		}
	}

	if len(t.Needs) > 0 {
		waiting := p.begin(t.Name, trace.SpanCommitWait, trace.Event{})
		var blocked []string
		for _, need := range t.Needs {
			select {
			case <-ctx.Done():
				waiting.end(ctx, ctx.Err(), trace.Event{})
				return ctx.Err()
			case <-done[need]:
			}
			p.mu.Lock()
			state := p.results[need].State
			p.mu.Unlock()
			if state == StateFailed || state == StateBlocked {
				blocked = append(blocked, need)
			}
		}
		result.Timing.CommitWaitSeconds = waiting.end(ctx, nil, trace.Event{})
		if len(blocked) > 0 {
			p.mu.Lock()
			result.State, result.Blocked = StateBlocked, blocked
			p.mu.Unlock()
			return nil
		}
	}
	if ctx.Err() != nil || staged == nil {
		return ctx.Err()
	}

	publishing := p.begin(t.Name, trace.SpanPublish, trace.Event{})
	counted, requests := product.MeasureRequests(ctx)
	descriptor, err := staged.Publish(counted,
		func(manifest oci.Descriptor) (bool, error) {
			return p.publisher.proven(counted, manifest.Digest)
		},
		func(manifest oci.Descriptor) error {
			signing := p.begin(t.Name, trace.SpanSign, trace.Event{})
			err := p.publisher.prove(counted, result.Key, manifest.Digest)
			result.Timing.SignSeconds = signing.end(ctx, err, trace.Event{})
			return err
		})
	costs := requestCosts(requests)
	costs.Bytes = staged.Size()
	result.Timing.PublishSeconds = publishing.end(ctx, err, costs)
	if err != nil {
		return fmt.Errorf("publish: %w", err)
	}
	result.Subject = descriptor.Digest.String()
	p.log(result)
	return nil
}

func requestCosts(requests *product.Requests) trace.Event {
	n, wait, headers := requests.Dispatch()
	return trace.Event{
		Retries: requests.Counts(), Requests: n,
		DispatchWait: int64(wait), Transport: int64(headers),
	}
}
