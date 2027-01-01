// Package sdkcandidate describes a temporary application input. The index
// carries no authority to publish or promote a version.
package sdkcandidate

import (
	"fmt"
	"regexp"
	"strings"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

const (
	Repository = "bitmeadowhq/bitmeadow"
	Workflow   = ".github/workflows/ci.yml"
	Registry   = "ghcr.io/bitmeadowhq/products"
	// Format identifies the contract read by independently installed CLIs.
	Format = 1
	Swift  = "6.4.4"
)

type Index struct {
	Format         int               `json:"format"`
	Swift          string            `json:"swift"`
	Repository     string            `json:"repository"`
	Workflow       string            `json:"workflow"`
	Event          string            `json:"event"`
	Run            int64             `json:"run"`
	Attempt        int               `json:"attempt"`
	VerdictAttempt int               `json:"verdictAttempt"`
	Revision       string            `json:"revision"`
	PR             int               `json:"pr,omitempty"`
	Head           string            `json:"head,omitempty"`
	Base           string            `json:"base,omitempty"`
	Expires        time.Time         `json:"expires"`
	Proof          string            `json:"proof,omitempty"`
	Assembly       string            `json:"assembly"`
	Targets        map[string]Target `json:"targets"`
}

type Target struct {
	Standing string            `json:"standing"`
	Key      string            `json:"key,omitempty"`
	Digest   string            `json:"digest,omitempty"`
	Product  string            `json:"product,omitempty"`
	Assets   []sdkformat.Asset `json:"assets,omitempty"`
}

var sha = regexp.MustCompile("^[0-9a-f]{40}$")
var key = regexp.MustCompile("^[0-9a-f]{64}$")
var digest = regexp.MustCompile("^sha256:[0-9a-f]{64}$")

// Validate checks the shape before using any name as a storage key.
// The transport must authenticate the attempt and protected proof separately.
func (i Index) Validate(now time.Time) error {
	if i.Format != Format || i.Swift != Swift {
		return fmt.Errorf("incompatible candidate format %d or Swift %s, update bitmeadow", i.Format, i.Swift)
	}
	if i.Repository != Repository || i.Workflow != Workflow || !sha.MatchString(i.Revision) || i.Run <= 0 || i.Attempt < 1 || i.VerdictAttempt < 1 || i.VerdictAttempt > i.Attempt || !digest.MatchString(i.Assembly) {
		return fmt.Errorf("invalid verification attempt")
	}
	if !now.Before(i.Expires) {
		return fmt.Errorf("candidate expired at %s", i.Expires)
	}
	switch i.Event {
	case "push":
		if !digest.MatchString(i.Proof) || i.PR != 0 || i.Head != "" || i.Base != "" {
			return fmt.Errorf("invalid protected proof")
		}
	case "pull_request":
		if i.Proof != "" || i.PR < 1 || !sha.MatchString(i.Head) || !sha.MatchString(i.Base) {
			return fmt.Errorf("invalid PR evidence")
		}
	default:
		return fmt.Errorf("invalid candidate event")
	}
	if len(i.Targets) != 5 {
		return fmt.Errorf("incomplete target inventory")
	}
	for _, name := range []string{"linux", "macos", "windows", "android", "web"} {
		t := i.Targets[name]
		if t.Standing == "failed" || t.Standing == "untested" {
			if t.Digest != "" || t.Key != "" || t.Product != "" || len(t.Assets) != 0 {
				return fmt.Errorf("unverified %s package", name)
			}
			continue
		}
		for _, asset := range t.Assets {
			if !strings.EqualFold(asset.Platform, name) || !key.MatchString(asset.Checksum) || asset.Name == "" {
				return fmt.Errorf("invalid %s asset", name)
			}
		}
		if i.Event == "push" && (t.Standing != "tested" || !digest.MatchString(t.Product)) || i.Event == "pull_request" && (t.Standing != "passed" || t.Product != "" && !digest.MatchString(t.Product)) || !key.MatchString(t.Key) || !digest.MatchString(t.Digest) || len(t.Assets) == 0 {
			return fmt.Errorf("invalid %s package evidence", name)
		}
	}
	return nil
}
