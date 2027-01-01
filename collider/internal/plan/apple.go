package plan

import (
	"context"
	"errors"
	"fmt"
	"os"
	"slices"
	"strconv"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

func newerXcode(declared, host string) bool {
	parse := func(s string) []int {
		value, ok := strings.CutPrefix(s, "Xcode ")
		if !ok {
			return nil
		}
		number, _, _ := strings.Cut(value, " ")
		parts := strings.Split(number, ".")
		if len(parts) > 3 {
			return nil
		}
		v := make([]int, 3)
		for i, part := range parts {
			n, err := strconv.Atoi(part)
			if err != nil || n < 0 {
				return nil
			}
			v[i] = n
		}
		return v
	}
	a, b := parse(declared), parse(host)
	return a != nil && b != nil && slices.Compare(b, a) > 0
}

// appleFramework preserves the declared product and replaces only the binary
// Swift module. Its own cache entry must never claim the library or objects:
// those still come from the attested product, fetched only if needed.
func (p *planner) appleFramework(ctx context.Context, t task.Task, env *task.Env, result *Result, observed map[string]string) (bool, error) {
	reload := t.Apple.Reload
	if p.FetchOnly {
		return false, nil
	}
	verified, err := p.find(ctx, t, result.Key, &result.Timing)
	if errors.Is(err, product.ErrMissing) || errors.Is(err, product.ErrUnproven) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	for _, slot := range t.Outputs {
		if d, ok := verified.Outputs[slot]; !ok || d.Digest.Validate() != nil {
			return false, fmt.Errorf("invalid declared output %s:%s", t.Name, slot)
		}
	}
	p.mu.Lock()
	p.remote[t.Name] = verified
	p.mu.Unlock()
	if reload == nil {
		for slot, output := range verified.Outputs {
			result.Outputs[slot] = output.Digest.String()
		}
		result.Subject = verified.Manifest.Digest.String()
		result.State = StateHit
		p.log(result)
		return true, nil
	}
	// Serialized Swift modules refer back to their package interface by
	// absolute path. Keep it available across runs and checkout changes,
	// including when the local binary module itself hits the account cache.
	if !p.DryRun {
		store, err := cache.Open("module-cache")
		if err != nil {
			return false, err
		}
		key := "interface-" + verified.Outputs["interface"].Digest.Encoded()
		lease, err := store.Use(ctx, key, func(path string) bool {
			info, err := os.Stat(path)
			return err == nil && info.IsDir()
		}, func(path string) error {
			tree, err := env.Fetch(ctx, t.Name, "interface")
			if err != nil {
				return err
			}
			return archive.Extract(tree, path)
		})
		if err != nil {
			return false, err
		}
		p.mu.Lock()
		p.interfaces = append(p.interfaces, lease)
		p.mu.Unlock()
		env.PackageInterface = lease.Path
	}
	inputs, err := p.inputs(ctx, *reload, env)
	if err != nil {
		return false, err
	}
	inputs.Tools = observed
	inputs.Consumed["interface"] = verified.Outputs["interface"].Digest.String()
	key, encoded, err := inputs.Key()
	if err != nil {
		return false, err
	}
	declared, original := result.Key, result.Inputs
	result.Key, result.Inputs, result.Local = key, encoded, true
	result.Differences = []string{"reload package interface from " + declared}
	_, err = p.produce(ctx, *reload, env, inputs, result, nil)
	if errors.Is(err, task.ErrInterfaceRejected) {
		fmt.Fprintf(p.Log, "%s: %v\nbuilding %s from source\n", t.Name, err, t.Name)
		p.mu.Lock()
		delete(p.remote, t.Name)
		delete(p.local, t.Name)
		p.mu.Unlock()
		result.Key, result.Inputs, result.Local = declared, original, false
		return false, nil
	}
	if err != nil {
		return false, err
	}
	for slot, output := range verified.Outputs {
		if slot != "module" {
			result.Outputs[slot] = output.Digest.String()
		}
	}
	return true, nil
}
