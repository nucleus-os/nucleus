// Package mavenrepo assembles the Maven repository a Gradle build resolves
// from without a network: every artifact the project's dependency
// verification metadata pins, in the layout Gradle reads.
package mavenrepo

import (
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/mavenrepo"

// origins are the repositories the Gradle project declares, in its order.
// The metadata pins an artifact's bytes and not where they came from, so
// each is asked in turn and the digest decides.
var origins = []string{
	"https://dl.google.com/dl/android/maven2",
	"https://repo.maven.apache.org/maven2",
	"https://plugins.gradle.org/m2",
}

// artifact is one pinned file of a component.
type artifact struct {
	Path, SHA256 string
}

// metadata is Gradle's dependency verification file.
type metadata struct {
	Components []struct {
		Group     string `xml:"group,attr"`
		Name      string `xml:"name,attr"`
		Version   string `xml:"version,attr"`
		Artifacts []struct {
			Name   string `xml:"name,attr"`
			SHA256 []struct {
				Value string `xml:"value,attr"`
			} `xml:"sha256"`
		} `xml:"artifact"`
	} `xml:"components>component"`
}

// read returns the artifacts a verification file pins, each at its path in
// a Maven repository.
func read(path string) ([]artifact, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var parsed metadata
	if err := xml.Unmarshal(data, &parsed); err != nil {
		return nil, fmt.Errorf("read %s: %w", path, err)
	}
	var artifacts []artifact
	for _, component := range parsed.Components {
		directory := filepath.Join(strings.ReplaceAll(component.Group, ".", "/"), component.Name, component.Version)
		for _, file := range component.Artifacts {
			location := filepath.Join(directory, file.Name)
			if len(file.SHA256) != 1 || !filepath.IsLocal(location) {
				return nil, fmt.Errorf("%s must pin %s:%s:%s %s by one SHA-256", path, component.Group, component.Name, component.Version, file.Name)
			}
			artifacts = append(artifacts, artifact{Path: location, SHA256: file.SHA256[0].Value})
		}
	}
	if len(artifacts) == 0 {
		return nil, fmt.Errorf("%s pins no artifact", path)
	}
	return artifacts, nil
}

// Repository acquires every artifact the verification file pins and lays
// them out as a Maven repository. Its key is that file, which Gradle
// checks every resolved artifact against as well.
func Repository(name, verification string) task.Task {
	return task.Task{
		Name: name, Role: role.Linux, Recipe: recipe, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{verification})
			return identity.Inputs{Sources: sources}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			artifacts, err := read(filepath.Join(env.Workspace, verification))
			if err != nil {
				return nil, err
			}
			root := filepath.Join(directory, "repository")
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, env.Execute(ctx, []task.Action{
				{
					Name: name + ".acquire", Class: task.Acquire,
					Func: func(ctx context.Context, _ io.Writer) error { return acquireAll(ctx, artifacts, root) },
				},
				{
					Name: name + ".archive", Class: task.Package, After: []string{name + ".acquire"},
					Func: func(context.Context, io.Writer) error { return archive.Write(root, output) },
				},
			})
		},
	}
}

// acquireAll stages every artifact at its path beneath root. The first
// failure ends it: an origin that limits the caller's rate is not asked
// for the artifacts that remain.
func acquireAll(ctx context.Context, artifacts []artifact, root string) error {
	for _, pinned := range artifacts {
		if err := os.MkdirAll(filepath.Dir(filepath.Join(root, pinned.Path)), 0755); err != nil {
			return err
		}
	}
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	var (
		group   sync.WaitGroup
		pending = make(chan artifact)
		memory  = &served{origin: map[string]string{}}
	)
	// Few enough at once that an origin does not limit the rate.
	for range 4 {
		group.Go(func() {
			for pinned := range pending {
				if ctx.Err() != nil {
					continue
				}
				if err := fetch(ctx, memory, pinned, filepath.Join(root, pinned.Path)); err != nil {
					cancel(err)
				}
			}
		})
	}
	for _, pinned := range artifacts {
		pending <- pinned
	}
	close(pending)
	group.Wait()
	return context.Cause(ctx)
}

// served remembers which origin served a group, so the group's other
// artifacts ask it first. A repository holds a publisher's group whole, and
// asking every origin in the declared order spends a request on the wrong
// one for most artifacts.
type served struct {
	lock   sync.Mutex
	origin map[string]string
}

// order returns the origins to ask for an artifact of group.
func (s *served) order(group string) []string {
	s.lock.Lock()
	defer s.lock.Unlock()
	first, ok := s.origin[group]
	if !ok {
		return origins
	}
	ordered := []string{first}
	for _, origin := range origins {
		if origin != first {
			ordered = append(ordered, origin)
		}
	}
	return ordered
}

func (s *served) record(group, origin string) {
	s.lock.Lock()
	defer s.lock.Unlock()
	s.origin[group] = origin
}

// fetch stages one artifact from the first origin that serves its bytes.
func fetch(ctx context.Context, memory *served, pinned artifact, destination string) error {
	// A path holds the group's directories, then the component's name and
	// version, then the file.
	group := filepath.Dir(filepath.Dir(filepath.Dir(pinned.Path)))
	var refused []error
	for _, origin := range memory.order(group) {
		err := acquire.Download(ctx, origin+"/"+filepath.ToSlash(pinned.Path), pinned.SHA256, destination)
		if err == nil {
			memory.record(group, origin)
			return nil
		}
		refused = append(refused, err)
	}
	return fmt.Errorf("acquire %s: %w", pinned.Path, errors.Join(refused...))
}
