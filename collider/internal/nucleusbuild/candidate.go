package nucleusbuild

import (
	"context"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/filelock"
	"github.com/nucleus-os/nucleus/collider/internal/sdkcandidate"
	"github.com/nucleus-os/nucleus/collider/internal/sdkformat"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpmstage"
)

type candidateKey struct{}
type candidate struct {
	pin                   Pin
	root, dir, app, tools string
	native                bool
	android               SDK
}

func selected(ctx context.Context) *candidate {
	c, _ := ctx.Value(candidateKey{}).(*candidate)
	return c
}

// Effective returns the build identity while Selection always reads the
// application's original release pin.
func Effective(ctx context.Context, project string) (Pin, error) {
	if c := selected(ctx); c != nil {
		return c.pin, nil
	}
	return Selection(project)
}

// CandidateSDK gives doctor and the APK builder the same verified install.
func CandidateSDK(ctx context.Context) (SDK, bool) {
	if c := selected(ctx); c != nil {
		return c.android, true
	}
	return SDK{}, false
}

// WithCandidate holds one private workspace through build and launch.
// Worktrees, targets, trust origins and attempts cannot share SwiftPM state.
func WithCandidate(ctx context.Context, s sdkcandidate.Selection, project, platform, path string, proton bool) (context.Context, func(), error) {
	key, err := sdkcandidate.ProjectKey(project)
	if err != nil {
		return ctx, nil, err
	}
	base, err := os.UserCacheDir()
	if err != nil {
		return ctx, nil, err
	}
	if proton {
		platform = "proton"
	}
	stores := filepath.Join(base, "nucleus", "candidates")
	directory, entry := filepath.Join(stores, "workspaces"), key[:24]+"-"+s.ID[:32]+"-"+platform
	if platform == "windows" {
		directory, entry = sdkrepo.WindowsWorkspace(base, key, s.ID)
	}
	build := cache.At(directory)
	lease, err := build.Use(ctx, entry, func(path string) bool {
		info, err := os.Lstat(path)
		return err == nil && info.IsDir()
	}, func(path string) error { return os.MkdirAll(path, 0700) })
	if err != nil {
		return ctx, nil, err
	}
	root := lease.Path
	file, err := filelock.Open(filepath.Join(root, "workspace.lock"))
	if err != nil {
		lease.Release()
		return ctx, nil, err
	}
	var tools cache.Lease
	closeWork := func() {
		if tools.Path != "" {
			tools.Release()
		}
		file.Close()
		lease.Release()
	}
	if err := filelock.Lock(ctx, file, filelock.Exclusive); err != nil {
		closeWork()
		return ctx, nil, err
	}
	_, _ = cache.Prune(12<<30, build)
	c := &candidate{root: root, dir: filepath.Join(root, "distribution"), app: filepath.Join(root, "app"), pin: Pin{"candidate-" + s.ID, s.Index.Revision}}
	if platform == "web" {
		toolStore := cache.At(filepath.Join(stores, "toolchains"))
		tools, err = toolStore.Use(ctx, s.ID, func(path string) bool {
			info, err := os.Lstat(path)
			return err == nil && info.IsDir()
		}, func(path string) error { return os.MkdirAll(path, 0700) })
		if err != nil {
			closeWork()
			return ctx, nil, err
		}
		c.tools = tools.Path
		_, _ = cache.Prune(8<<30, toolStore)
	}
	if c.pin.Revision == "" {
		c.pin.Revision = s.Index.Assembly
	}
	if err := c.stage(project, platform, path); err != nil {
		closeWork()
		return ctx, nil, err
	}
	return context.WithValue(ctx, candidateKey{}, c), closeWork, nil
}

func (c *candidate) stage(project, platform, path string) error {
	if err := os.RemoveAll(c.dir); err != nil {
		return err
	}
	c.native = platform != "web" && platform != "android" && platform != "proton"
	if !c.native {
		if _, err := sdkrepo.Open(path, c.dir); err != nil {
			return err
		}
		if platform == "android" {
			data, err := os.ReadFile(filepath.Join(c.dir, sdkformat.PackageDirectory, "NucleusAndroid.json"))
			if err != nil {
				return err
			}
			c.android, err = install(filepath.Join(c.root, "android"), c.pin, data, filepath.Join(c.dir, "NucleusAndroid-arm64-v8a.zip"))
			return err
		}
		if platform == "web" {
			return nil
		}
	}
	temp, err := os.MkdirTemp(c.root, "app-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(temp)
	entries, err := os.ReadDir(project)
	if err != nil {
		return err
	}
	for _, e := range entries {
		name := e.Name()
		if name == ".git" || name == ".build" || name == ".swiftpm" || name == ".nucleus" {
			continue
		}
		if strings.HasPrefix(name, "Package@") && strings.HasSuffix(name, ".swift") {
			return fmt.Errorf("candidate overrides require one Package.swift")
		}
		from, to := filepath.Join(project, name), filepath.Join(temp, name)
		if e.IsDir() {
			err = swiftpmstage.CopyTree(from, to)
		} else if e.Type().IsRegular() {
			err = swiftpmstage.CopyFile(from, to, 0644)
		} else {
			return fmt.Errorf("unsupported package entry %s", from)
		}
		if err != nil {
			return err
		}
	}
	if c.native {
		local, err := sdkrepo.Mount(path, c.dir, filepath.Join(c.root, "cache"))
		if err != nil {
			return err
		}
		data, err := os.ReadFile(filepath.Join(temp, "Package.swift"))
		if err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(temp, "Package@swift-6.4.swift"), sdkrepo.Override(data, local), 0644); err != nil {
			return err
		}
	}
	return swiftpmstage.Install(temp, c.app)
}

type dependencyPin struct {
	Identity, Kind, Location string
	State                    struct{ Revision, Version, Branch string }
}

func otherPins(root string) (map[string]dependencyPin, error) {
	var lock struct{ Pins []dependencyPin }
	if err := read(filepath.Join(root, "Package.resolved"), &lock); err != nil && !os.IsNotExist(err) {
		return nil, err
	}
	pins := map[string]dependencyPin{}
	for _, p := range lock.Pins {
		if p.Identity != "nucleus-sdk" {
			pins[p.Identity] = p
		}
	}
	return pins, nil
}

// Resolve before running plug-ins. A new manifest location must not
// change another dependency's selection in the scratch package.
func (c *candidate) resolve(ctx context.Context, project string) error {
	before, err := otherPins(project)
	if err != nil {
		return err
	}
	if _, err := swiftPM(ctx, c.app, "package", "resolve"); err != nil {
		return err
	}
	after, err := otherPins(c.app)
	if err != nil {
		return err
	}
	if !maps.Equal(before, after) {
		return fmt.Errorf("candidate resolution changed unrelated dependencies, resolve the original package first")
	}
	return nil
}

func swiftPM(ctx context.Context, project, verb string, args ...string) ([]byte, error) {
	opts := []string{verb}
	if c := selected(ctx); c != nil {
		opts = append(opts, sdkrepo.SwiftPMPaths(c.root)...)
	} else {
		opts = append(opts, "--disable-automatic-resolution")
	}
	return run(ctx, project, "swift", append(opts, args...)...)
}
