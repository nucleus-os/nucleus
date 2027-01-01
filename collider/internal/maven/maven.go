// Package maven assembles an offline repository from Gradle verification metadata.
package maven

import (
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"
	"sync"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
)

// repositories are the Maven repositories the Gradle project declares, in
// its order. The metadata pins an artifact's bytes and not where they came
// from, so each is asked in turn and the digest decides.
var repositories = []string{
	"https://dl.google.com/dl/android/maven2",
	"https://repo.maven.apache.org/maven2",
	"https://plugins.gradle.org/m2",
}

// Artifact is one pinned file of a component.
type Artifact struct {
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

// ReadVerification returns the artifacts a verification file pins, each at
// its path in a Maven repository.
func ReadVerification(verification string) ([]Artifact, error) {
	data, err := os.ReadFile(verification)
	if err != nil {
		return nil, err
	}
	var parsed metadata
	if err := xml.Unmarshal(data, &parsed); err != nil {
		return nil, fmt.Errorf("read %s: %w", verification, err)
	}
	var artifacts []Artifact
	for _, component := range parsed.Components {
		directory := path.Join(strings.ReplaceAll(component.Group, ".", "/"), component.Name, component.Version)
		for _, file := range component.Artifacts {
			location := path.Join(directory, file.Name)
			if len(file.SHA256) != 1 || !filepath.IsLocal(location) {
				return nil, fmt.Errorf("%s must pin %s:%s:%s %s by one SHA-256", verification, component.Group, component.Name, component.Version, file.Name)
			}
			artifacts = append(artifacts, Artifact{Path: location, SHA256: file.SHA256[0].Value})
		}
	}
	if len(artifacts) == 0 {
		return nil, fmt.Errorf("%s pins no artifact", verification)
	}
	return artifacts, nil
}

// AcquireAll stages every artifact at its path beneath root.
func AcquireAll(ctx context.Context, artifacts []Artifact, root string, download func(context.Context, string, string, string) error) error {
	for _, pinned := range artifacts {
		if err := os.MkdirAll(filepath.Dir(filepath.Join(root, pinned.Path)), 0755); err != nil {
			return err
		}
	}
	memory := &remembered{repository: map[string]string{}}
	return acquire.Each(ctx, artifacts, func(ctx context.Context, pinned Artifact) error {
		return fetchArtifact(ctx, memory, download, pinned, filepath.Join(root, pinned.Path))
	})
}

// remembered is which repository served each group, so the group's other
// artifacts ask it first. A repository holds a publisher's group whole, and
// asking every repository in the declared order spends a request on the
// wrong one for most artifacts.
type remembered struct {
	lock       sync.Mutex
	repository map[string]string
}

// order returns the repositories to ask for an artifact of group.
func (r *remembered) order(group string) []string {
	r.lock.Lock()
	defer r.lock.Unlock()
	first, ok := r.repository[group]
	if !ok {
		return repositories
	}
	ordered := []string{first}
	for _, repository := range repositories {
		if repository != first {
			ordered = append(ordered, repository)
		}
	}
	return ordered
}

func (r *remembered) record(group, repository string) {
	r.lock.Lock()
	defer r.lock.Unlock()
	r.repository[group] = repository
}

// fetchArtifact stages one artifact from the first repository that serves
// its bytes.
func fetchArtifact(ctx context.Context, memory *remembered, download func(context.Context, string, string, string) error, pinned Artifact, destination string) error {
	// A path holds the group's directories, then the component's name and
	// version, then the file.
	group := filepath.Dir(filepath.Dir(filepath.Dir(pinned.Path)))
	var refused []error
	for _, repository := range memory.order(group) {
		err := download(ctx, repository+"/"+filepath.ToSlash(pinned.Path), pinned.SHA256, destination)
		if err == nil {
			memory.record(group, repository)
			return nil
		}
		refused = append(refused, err)
	}
	return fmt.Errorf("acquire %s: %w", pinned.Path, errors.Join(refused...))
}
