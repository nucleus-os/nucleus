package main

import (
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cijobs"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cirun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
)

// pack writes value as gzip JSON in base64, on one line: a plan's maps pass
// between jobs in environment variables, whose length the systems limit.
func pack(output io.Writer, value any) error {
	encoded := base64.NewEncoder(base64.StdEncoding, output)
	compressed := gzip.NewWriter(encoded)
	if err := json.NewEncoder(compressed).Encode(value); err != nil {
		return err
	}
	if err := compressed.Close(); err != nil {
		return err
	}
	return encoded.Close()
}

// unpack reads what pack wrote into value.
func unpack(packed string, value any) error {
	compressed, err := gzip.NewReader(base64.NewDecoder(base64.StdEncoding, strings.NewReader(packed)))
	if err != nil {
		return err
	}
	defer compressed.Close()
	return json.NewDecoder(compressed).Decode(value)
}

// producers names the job that produces each task of a run.
func producers(jobs []cijobs.Job) map[string]string {
	owner := map[string]string{}
	for _, job := range jobs {
		for name := range strings.FieldsSeq(job.Tasks) {
			owner[name] = job.Name
		}
	}
	return owner
}

// watchProducers has a hosted job's waits stop once the job that produces
// what they wait for has ended. packed is the plan's producers output, empty
// for a run that plans none.
func watchProducers(options *plan.Options, packed string) error {
	if packed == "" {
		return nil
	}
	if err := unpack(packed, &options.Producers); err != nil {
		return fmt.Errorf("read COLLIDER_PRODUCERS: %w", err)
	}
	attempt, err := attemptOfJob("COLLIDER_PRODUCERS")
	if err != nil {
		return err
	}
	client := cirun.ReadClient(secrets.coverage)
	options.Ended = func(ctx context.Context) (map[string]string, error) {
		jobs, err := cirun.Conclusions(ctx, client, attempt.run, attempt.attempt)
		if err != nil {
			return nil, err
		}
		conclusions := map[string]string{}
		for _, job := range jobs {
			if job.Ended() {
				conclusions[job.Name] = job.Result
			}
		}
		return conclusions, nil
	}
	return nil
}
