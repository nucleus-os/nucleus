package catalog

import (
	"context"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

func TestMobileSDKPackage(t *testing.T) {
	const name = "sdk.test-package.ios"
	products := localClosure(Local(framework.Release, []string{name}), name)
	root, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	keys, err := plan.Keys(t.Context(), root, products, plan.EveryOutputFollowsItsKey)
	if err != nil {
		t.Fatal(err)
	}
	var archives int
	for i, p := range products {
		if p.Name == name {
			edited := slices.Clone(products)
			edited[i].Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
				in, err := p.Inputs(ctx, env)
				in.Sources = slices.Clone(in.Sources)
				for j, source := range in.Sources {
					if source.Path == "sdk/ios/PrivacyInfo.xcprivacy" {
						in.Sources[j].Object = strings.Repeat("a", len(source.Object))
					}
				}
				return in, err
			}
			next, err := plan.Keys(t.Context(), root, edited, plan.EveryOutputFollowsItsKey)
			if err != nil {
				t.Fatal(err)
			}
			if changes := changed(keys, next); !slices.Equal(changes, []string{name}) {
				t.Fatalf("privacy manifest changed %v", changes)
			}
		}
		if strings.HasPrefix(p.Name, "framework.MobileProbe.") || strings.HasPrefix(p.Name, "framework.MacHost.") || strings.HasPrefix(p.Name, "framework.BitmeadowGPU.") {
			t.Fatalf("unexpected package dependency %s", p.Name)
		}
		if !strings.HasPrefix(p.Name, "sdk.archive.") {
			continue
		}
		archives++
		for _, module := range []string{"Bitmeadow", "BitmeadowFoundation", "UIKitHost"} {
			if !slices.ContainsFunc(p.Needs, func(need string) bool {
				return strings.HasPrefix(need, "framework."+module+".sdk.")
			}) {
				t.Fatalf("%s missing %s", p.Name, module)
			}
		}
		edited := slices.Clone(products)
		edited[i].Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			in, err := p.Inputs(ctx, env)
			in.Arguments = append(in.Arguments, "change-archive")
			return in, err
		}
		next, err := plan.Keys(t.Context(), root, edited, plan.EveryOutputFollowsItsKey)
		if err != nil {
			t.Fatal(err)
		}
		if changes := changed(keys, next); len(changes) != 2 || !slices.Contains(changes, name) {
			t.Fatalf("%s changed %v", p.Name, changes)
		}
	}
	if archives != 2 {
		t.Fatalf("got %d mobile archives", archives)
	}
}

func TestMobileDestinations(t *testing.T) {
	root, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	for _, d := range []macroot.Mobile{macroot.Device, macroot.Simulator} {
		t.Run(d.Name, func(t *testing.T) {
			name := "app.MobileProbe." + d.Name
			tasks := localClosure(Local(framework.Release, []string{name}), name)
			if len(tasks) == 0 {
				t.Fatal("missing probe")
			}
			keys, err := plan.Keys(t.Context(), root, tasks, plan.EveryOutputFollowsItsKey)
			if err != nil {
				t.Fatal(err)
			}
			hasMetal, hasUI, hasSkia, hasHost, hasPresentation := false, false, false, false, false
			for i, p := range tasks {
				if p.Role != role.MacOS || p.Target != d.Name {
					t.Fatalf("wrong execution role or destination: %s %s %s", p.Name, p.Role, p.Target)
				}
				if strings.HasPrefix(p.Name, "framework.Mac") || strings.HasPrefix(p.Name, "framework.GPUMetal.") {
					t.Fatalf("host-specific import %s", p.Name)
				}
				if strings.HasPrefix(p.Name, "framework.CompositionMetal.") {
					hasMetal = true
				}
				if strings.HasPrefix(p.Name, "framework.UIKitHost.") {
					hasHost = true
				}
				if strings.HasPrefix(p.Name, "framework.ApplePresentation.") {
					hasPresentation = true
				}
				if strings.HasPrefix(p.Name, "framework.BitmeadowUI.sdk.") {
					hasUI = true
				}
				if strings.HasPrefix(p.Name, "skia.prebuilt.") {
					hasSkia = true
					if p.Name != "skia.prebuilt."+d.Name {
						t.Fatal(p.Name)
					}
				}
				checkEdit := func(source string) []string {
					t.Helper()
					edited := slices.Clone(tasks)
					edited[i].Inputs = func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
						inputs, err := p.Inputs(ctx, env)
						if source == "" {
							inputs.Arguments = append(slices.Clone(inputs.Arguments), "changed-build-option")
						}
						inputs.Sources = slices.Clone(inputs.Sources)
						for j, src := range inputs.Sources {
							if filepath.Base(src.Path) == source {
								inputs.Sources[j].Object = strings.Repeat("a", len(src.Object))
							}
						}
						return inputs, err
					}
					next, err := plan.Keys(t.Context(), root, edited, plan.EveryOutputFollowsItsKey)
					if err != nil {
						t.Fatal(err)
					}
					names := changed(keys, next)
					if !slices.Contains(names, name) {
						t.Fatalf("edit to %s did not reach %s", p.Name, name)
					}
					return names
				}
				switch {
				case strings.HasPrefix(p.Name, "framework.MobileProbe.objects."):
					// A fixture edit reaches only the fixture, its link and the bundle.
					if names := checkEdit("MobileProbe.swift"); len(names) != 3 {
						t.Fatalf("fixture edit changed %v", names)
					}
				case strings.HasPrefix(p.Name, "framework.CompositionMetal.sdk."):
					if names := checkEdit("CompositionShaders.swift"); slices.Contains(names, "skia.prebuilt."+d.Name) {
						t.Fatalf("composer shader edit invalidated Skia: %v", names)
					}
				case strings.HasPrefix(p.Name, "skia.prebuilt."):
					checkEdit("")
				}
			}
			if !hasHost || !hasUI || !hasSkia || hasMetal != (d == macroot.Device) || hasPresentation != hasMetal {
				t.Fatalf("UIKit %t UI %t Skia %t presentation %t Metal 4 %t", hasHost, hasUI, hasSkia, hasPresentation, hasMetal)
			}
			args := skia.Mobile(d).KeyArguments()
			if !slices.Contains(args, `ios_min_target="27.0"`) || !slices.Contains(args, "ios_use_simulator="+strconv.FormatBool(d == macroot.Simulator)) {
				t.Fatal(args)
			}
		})
	}
}
