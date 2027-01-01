package product

import (
	"context"
	"fmt"
	"strconv"

	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
)

// An inventory lists what one attempt of a protected run resolved in the
// store: every hosted task with its key, the manifest and layers of the
// product the store held for it, and what it reads. It is the durable record
// of a retention root, kept beyond the lifetime of the run's logs. Nothing
// reads it to build or to release: it names what to keep, and grants no
// authority to reuse or publish any of it.
const (
	inventoryType     = "application/vnd.bitmeadow.run-inventory"
	inventoryMedia    = "application/vnd.bitmeadow.run-inventory+json"
	runAnnotation     = "cloud.bitmeadow.run"
	attemptAnnotation = "cloud.bitmeadow.attempt"
	stageAnnotation   = "cloud.bitmeadow.inventory"
)

// The stages at which an attempt is inventoried.
const (
	// Opened is the plan's inventory, recorded before any job of the attempt
	// publishes: it names every key the attempt may publish under, so work
	// in flight has a record from its first product on. An attempt with no
	// later stage was interrupted.
	Opened = "opened"
	// Closed is the inventory once the attempt's other jobs have ended.
	Closed = "closed"
	// Swept is a sweep's inventory, recorded once every product it names
	// was rebuilt alike.
	Swept = "swept"
)

// A Stage names one inventory: the attempt of a run, and when it was taken.
type Stage struct {
	Revision string
	Run      int64
	Attempt  int
	Stage    string
}

func (s Stage) tag() (string, error) {
	if s.Run <= 0 || s.Attempt <= 0 {
		return "", fmt.Errorf("invalid run attempt %d.%d", s.Run, s.Attempt)
	}
	if s.Stage != Opened && s.Stage != Closed && s.Stage != Swept {
		return "", fmt.Errorf("invalid inventory stage %q", s.Stage)
	}
	return fmt.Sprintf("inventory-%d-%d-%s", s.Run, s.Attempt, s.Stage), nil
}

func (s Stage) record(listing *oci.Descriptor) record {
	return record{
		artifactType: inventoryType,
		annotations: map[string]string{
			revisionAnnotation: s.Revision, runAnnotation: strconv.FormatInt(s.Run, 10),
			attemptAnnotation: strconv.Itoa(s.Attempt), stageAnnotation: s.Stage,
		},
		detail: listing,
	}
}

// MarkInventory records listing as the inventory of stage and returns the
// manifest that holds the record. sign signs the record's digest with the
// job's identity, for the tag that will carry it.
func MarkInventory(ctx context.Context, target oras.Target, stage Stage, listing []byte,
	sign func(tag string, subject digest.Digest) ([]byte, error)) (oci.Descriptor, error) {
	tag, err := stage.tag()
	if err != nil {
		return oci.Descriptor{}, err
	}
	if !revisionName.MatchString(stage.Revision) {
		return oci.Descriptor{}, fmt.Errorf("invalid revision %q", stage.Revision)
	}
	return stage.record(detailed(inventoryMedia, listing)).write(ctx, target, tag, listing,
		func(subject digest.Digest) ([]byte, error) { return sign(tag, subject) })
}

// Inventory returns the listing recorded for a stage of a run's attempt,
// which check accepts, with the revision it was taken at and the manifest
// that holds it. stage names the run, the attempt and the stage; the record
// supplies the revision.
func Inventory(ctx context.Context, target oras.ReadOnlyTarget, stage Stage,
	check func(proof []byte, subject digest.Digest) error) ([]byte, Stage, oci.Descriptor, bool, error) {
	tag, err := stage.tag()
	if err != nil {
		return nil, Stage{}, oci.Descriptor{}, false, err
	}
	found, descriptor, ok, err := readRecord(ctx, target, tag, inventoryType, check)
	if err != nil || !ok {
		return nil, Stage{}, oci.Descriptor{}, false, err
	}
	stage.Revision = found.annotations[revisionAnnotation]
	stated := stage.record(found.detail)
	if found.detail == nil || found.detail.MediaType != inventoryMedia || !revisionName.MatchString(stage.Revision) ||
		len(found.annotations) != len(stated.annotations) {
		return nil, Stage{}, oci.Descriptor{}, false, nil
	}
	for name, value := range stated.annotations {
		if found.annotations[name] != value {
			return nil, Stage{}, oci.Descriptor{}, false, nil
		}
	}
	listing, err := found.read(ctx, target)
	if err != nil {
		return nil, Stage{}, oci.Descriptor{}, false, err
	}
	return listing, stage, descriptor, true, nil
}

// Inventory returns the listing protected main recorded for a stage of a
// run's attempt. A sweep runs under its own workflow, so its inventory
// carries that workflow's proof and no other stage accepts it. A push and a
// qualification each close their own attempt.
func (v *Verifier) Inventory(ctx context.Context, target oras.ReadOnlyTarget, stage Stage) ([]byte, Stage, oci.Descriptor, bool, error) {
	check := v.checkBundle
	switch stage.Stage {
	case Swept:
		check = v.checkSweepBundle
	case Closed:
		check = v.checkQualified
	}
	return Inventory(ctx, target, stage, check)
}
