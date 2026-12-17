package cijobs

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// PolicyPath is the hosted availability policy, relative to the checkout:
// the one place a target or a runner role is taken out of hosted runs. It is
// no product input and no role declaration, so changing it changes no key,
// and nothing but a reviewed edit changes it: a failed job never does.
const PolicyPath = "collider/hosted-availability.json"

// A Suspension takes one target, or every task of one runner role, out of
// hosted runs until its condition for resuming is observed. A suspended
// target's tasks still run where a task of another scope reads them. A
// suspended role runs nothing, and the targets it hosts go with it.
type Suspension struct {
	Target string `json:"target,omitempty"`
	Role   string `json:"role,omitempty"`
	// Owner is who watches for Resume and removes the entry.
	Owner string `json:"owner"`
	// Reason is what hosted CI cannot do for now.
	Reason string `json:"reason"`
	// Resume is the observable condition under which the entry goes.
	Resume string `json:"resume"`
}

// names is what the suspension takes out, as a report names it.
func (s Suspension) names() string {
	if s.Role != "" {
		return "the " + s.Role + " role"
	}
	return s.Target
}

// Statement says what is suspended and why. It is the reason of every task
// the suspension takes out of a run.
func (s Suspension) Statement() string { return s.names() + " is suspended: " + s.Reason }

// Policy is the suspensions in force. None enables every hosted check.
type Policy struct {
	Suspensions []Suspension `json:"suspensions"`
}

// Availability is what hosted CI can verify: the role whose runners host
// each target, and the suspensions in force.
type Availability struct {
	Hosts  map[string]string
	Policy Policy
}

// LoadPolicy reads the checkout's hosted availability policy and holds it to
// hosts, which names the role that hosts each target.
func LoadPolicy(workspace string, hosts map[string]string) (Policy, error) {
	data, err := os.ReadFile(filepath.Join(workspace, filepath.FromSlash(PolicyPath)))
	if err != nil {
		return Policy{}, fmt.Errorf("read the hosted availability policy: %w", err)
	}
	policy, err := ParsePolicy(data, hosts)
	if err != nil {
		return Policy{}, fmt.Errorf("%s: %w", PolicyPath, err)
	}
	return policy, nil
}

// ParsePolicy reads a policy and refuses what it cannot act on exactly: a
// field it does not know, an entry that names no target or role or one that
// hosted CI does not have, an entry without its owner, reason or condition
// for resuming, and a second entry for what one already suspends.
func ParsePolicy(data []byte, hosts map[string]string) (Policy, error) {
	var read struct {
		Suspensions *[]Suspension `json:"suspensions"`
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&read); err != nil {
		return Policy{}, err
	}
	if _, err := decoder.Token(); err != io.EOF {
		return Policy{}, fmt.Errorf("data follows the policy")
	}
	if read.Suspensions == nil {
		return Policy{}, fmt.Errorf("the policy lists no suspensions; an empty list suspends nothing")
	}
	policy := Policy{Suspensions: *read.Suspensions}
	roles := map[string]bool{}
	for index, entry := range policy.Suspensions {
		where := fmt.Sprintf("suspension %d", index+1)
		switch {
		case (entry.Target == "") == (entry.Role == ""):
			return Policy{}, fmt.Errorf("%s names a target or a role, one of them", where)
		case entry.Role != "":
			if _, ok := Runners[entry.Role]; !ok {
				return Policy{}, fmt.Errorf("%s names the role %q; hosted runners have %s", where, entry.Role, known(Runners))
			}
			roles[entry.Role] = true
		default:
			if _, ok := hosts[entry.Target]; !ok {
				return Policy{}, fmt.Errorf("%s names the target %q; the catalog has %s", where, entry.Target, known(hosts))
			}
		}
		for _, field := range [][2]string{{"an owner", entry.Owner}, {"a reason", entry.Reason}, {"a condition for resuming", entry.Resume}} {
			if strings.TrimSpace(field[1]) == "" {
				return Policy{}, fmt.Errorf("%s of %s lacks %s", where, entry.names(), field[0])
			}
		}
		for _, earlier := range policy.Suspensions[:index] {
			if earlier.Target == entry.Target && earlier.Role == entry.Role {
				return Policy{}, fmt.Errorf("%s repeats the suspension of %s", where, entry.names())
			}
		}
	}
	// A role's suspension already suspends what it hosts.
	for index, entry := range policy.Suspensions {
		if entry.Target != "" && roles[hosts[entry.Target]] {
			return Policy{}, fmt.Errorf("suspension %d names %s, which the suspension of the %s role already covers",
				index+1, entry.Target, hosts[entry.Target])
		}
	}
	return policy, nil
}

// known lists a declaration's names.
func known[V any](declared map[string]V) string {
	names := make([]string, 0, len(declared))
	for name := range declared {
		names = append(names, name)
	}
	slices.Sort(names)
	return strings.Join(names, ", ")
}
