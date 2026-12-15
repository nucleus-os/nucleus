package webtrial

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/explain"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/website"
)

// Resolve the real Linux recipes only in the opt-in build. Substitute
// changed source identities without editing a developer's checkout.
func TestBrowserApplicationReuse(t *testing.T) {
	if stage := os.Getenv("WEB_TRIAL"); stage != "build" && stage != "web-products" {
		t.Skip("needs local browser tools")
	}
	root, err := filepath.Abs("../../..")
	check(t)(err)
	names := []string{"web.app.browser"}
	for _, name := range website.Names {
		names = append(names, website.Name(name))
	}
	var products []task.Task
	for _, p := range catalog.Local(framework.Release, names) {
		if strings.HasPrefix(p.Name, "web.") {
			products = append(products, p)
		}
	}
	resolve := func(path string, assume plan.Assume) explain.Set {
		tasks := slices.Clone(products)
		for i, p := range tasks {
			tasks[i].Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
				in, err := p.Inputs(ctx, env)
				for j, s := range in.Sources {
					if s.Path == path {
						in.Sources[j].Object = "changed"
					}
				}
				return in, err
			}
		}
		keys, err := plan.Keys(t.Context(), root, tasks, assume)
		check(t)(err)
		return keys
	}
	baseline := resolve("", plan.EveryOutputFollowsItsKey)
	verify := func(path string, assume plan.Assume, want ...string) {
		next := resolve(path, assume)
		var changed []string
		for name, before := range baseline {
			if next[name].Key != before.Key {
				changed = append(changed, name)
			}
		}
		slices.Sort(changed)
		if !slices.Equal(changed, want) {
			t.Errorf("%s reached %v, want %v", path, changed, want)
		}
	}
	verify("platforms/web/trial/Pelagia.swift", plan.EveryOutputFollowsItsKey, "web.app.pelagia", "web.site.pelagia")
	verify("platforms/web/Runtime/canvas.js", plan.EveryOutputFollowsItsKey, "web.runtime", "web.site.land", "web.site.notes", "web.site.orbit", "web.site.pelagia", "web.site.showcase")
	verify("platforms/web/trial/survey.txt", plan.EveryOutputFollowsItsKey, "web.site.notes")
	const host = "platforms/web/Sources/NucleusWebHost/WebAppHost.swift"
	verify(host, plan.EveryOutputFollowsItsKey, "web.app.notes", "web.app.orbit", "web.app.pelagia", "web.host", "web.site.notes", "web.site.orbit", "web.site.pelagia")
	verify(host, func(producer, key, slot string) string {
		return plan.EveryOutputFollowsItsKey(producer, baseline[producer].Key, slot)
	}, "web.host")
}
