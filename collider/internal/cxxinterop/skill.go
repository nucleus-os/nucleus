// Package cxxinterop renders the swift-cxx-interop agent skill's references
// from Swift.org's Swift/C++ interoperability guides at a pinned revision.
package cxxinterop

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"
	"unicode"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const recipe = identity.Module + "/internal/cxxinterop"

// Root holds the rendered references; the skill's own SKILL.md and agent
// metadata beside it are written by hand.
const Root = ".agents/skills/swift-cxx-interop/references"

// The pinned Swift.org revision and the SHA-256 of each file read from it.
// Updating the skill bumps these together.
const (
	repository = "swiftlang/swift-org-website"
	revision   = "76f5636bc0aca99a251c97770e68ab42a2dfe585"
)

type upstream struct{ path, sum string }

var (
	guide       = upstream{"documentation/cxx-interop/index.md", "7308102ba8ac8d3f0c31d05f518a4d231815c931aab8d6cc1ac8a16ebdfb48fb"}
	safeInterop = upstream{"documentation/cxx-interop/safe-interop/index.md", "ef4bc1873feb4122f04088cd11370d4980495ba82bd879745b5949c376ab97b5"}
	license     = upstream{"LICENSE.txt", "167beb36f181bd163c93c6feb45c68e5f9462fe1af55b278f7bfd1df20e673a3"}
)

func (file upstream) url() string {
	return "https://raw.githubusercontent.com/" + repository + "/" + revision + "/" + file.path
}

// Generate is the portable task whose tree is the rendered references.
func Generate(name string) task.Task {
	return task.Task{
		Name:    name,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{
				repository, revision, guide.sum, safeInterop.sum, license.sum,
			}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			read := func(file upstream) (string, error) {
				destination := filepath.Join(directory, "upstream", filepath.FromSlash(file.path))
				if err := os.MkdirAll(filepath.Dir(destination), 0o755); err != nil {
					return "", err
				}
				if err := acquire.Download(ctx, file.url(), file.sum, destination); err != nil {
					return "", err
				}
				data, err := os.ReadFile(destination)
				return string(data), err
			}
			guideSource, err := read(guide)
			if err != nil {
				return nil, err
			}
			safeSource, err := read(safeInterop)
			if err != nil {
				return nil, err
			}
			licenseText, err := read(license)
			if err != nil {
				return nil, err
			}
			files, err := Render(guideSource, safeSource, licenseText)
			if err != nil {
				return nil, err
			}
			stage := filepath.Join(directory, "stage")
			for name, data := range files {
				target := filepath.Join(stage, filepath.FromSlash(path.Join(Root, name)))
				if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
					return nil, err
				}
				if err := os.WriteFile(target, []byte(data), 0o644); err != nil {
					return nil, err
				}
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	}
}

// Render returns the reference files, by name under Root, for the guide, the
// safe interoperability guide, and the license as Swift.org holds them.
func Render(guideSource, safeSource, licenseText string) (map[string]string, error) {
	if !strings.HasPrefix(guideSource, "---\n") || !strings.Contains(guideSource, "title: Mixing Swift and C++") ||
		!strings.Contains(guideSource, "## Introduction") || !strings.Contains(guideSource, "## Appendix") {
		return nil, fmt.Errorf("%s has an unexpected structure", guide.path)
	}
	if !strings.HasPrefix(safeSource, "---\n") || !strings.Contains(safeSource, "title: Safely Mixing Swift and C/C++") ||
		!strings.Contains(safeSource, "## Introduction") {
		return nil, fmt.Errorf("%s has an unexpected structure", safeInterop.path)
	}
	if !strings.Contains(licenseText, "Apache License") || !strings.Contains(licenseText, "Version 2.0") {
		return nil, fmt.Errorf("%s is not the Apache License 2.0", license.path)
	}
	mixing, err := expandContents(guideSource)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", guide.path, err)
	}
	safe, err := expandContents(safeSource)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", safeInterop.path, err)
	}
	return map[string]string{
		"mixing-swift-and-cxx.md": mixing,
		"safe-interop.md":         safe,
		"swift-org-license.txt":   licenseText,
		"topic-index.md":          topicIndex(mixing, safe),
		"upstream.md":             provenance(mixing, safe, licenseText),
	}, nil
}

// placeholder is Jekyll's site-only table of contents, which a Markdown
// reader would show as literal text.
const placeholder = "## Table of Contents\n{:.no_toc}\n\n* TOC\n{:toc}"

type heading struct {
	line, level int
	title       string
}

// headings returns the level 2 through 4 headings of source's lines.
func headings(lines []string) []heading {
	var found []heading
	for index, line := range lines {
		level := len(line) - len(strings.TrimLeft(line, "#"))
		if level < 2 || level > 4 || !strings.HasPrefix(line[level:], " ") {
			continue
		}
		found = append(found, heading{index + 1, level, line[level+1:]})
	}
	return found
}

// expandContents replaces the placeholder with the linked table of contents
// it stands for on Swift.org.
func expandContents(source string) (string, error) {
	if strings.Count(source, placeholder) != 1 {
		return "", fmt.Errorf("unexpected table-of-contents placeholder")
	}
	var entries []string
	for _, h := range headings(strings.Split(source, "\n")) {
		if h.title == "Table of Contents" {
			continue
		}
		entries = append(entries, strings.Repeat("  ", h.level-2)+"- ["+h.title+"](#"+anchor(h.title)+")")
	}
	if len(entries) == 0 {
		return "", fmt.Errorf("no headings for the table of contents")
	}
	return strings.Replace(source, placeholder, strings.Join(append([]string{"## Table of Contents", ""}, entries...), "\n"), 1), nil
}

// anchor is the fragment kramdown gives a heading.
func anchor(title string) string {
	var out strings.Builder
	pending := false
	for _, r := range strings.ToLower(title) {
		switch {
		case unicode.IsLetter(r) || unicode.IsNumber(r) || r == '_':
			if pending && out.Len() > 0 {
				out.WriteByte('-')
			}
			out.WriteRune(r)
			pending = false
		case unicode.IsSpace(r) || r == '-':
			pending = true
		}
	}
	return out.String()
}

func topicIndex(mixing, safe string) string {
	sections := []string{
		"# Topic index",
		"",
		"Both vendored pages preserve the canonical Swift.org content with the site-only Jekyll TOC placeholders expanded into linked Markdown tables of contents. The generated heading tables below provide exact line ranges for agent navigation.",
		"",
	}
	sections = appendIndex(sections, mixing, "mixing-swift-and-cxx.md", "Mixing Swift and C++")
	sections = appendIndex(sections, safe, "safe-interop.md", "Safely Mixing Swift and C/C++")
	sections = append(sections,
		"## Live companion pages",
		"",
		"These companion pages are not duplicated here:",
		"",
		"- [Supported features and constraints](https://www.swift.org/documentation/cxx-interop/status/)",
		"- [Mixed-language project and build setup](https://www.swift.org/documentation/cxx-interop/project-build-setup/)",
		"",
		"Consult them for toolchain/platform support, current limitations, and build-system behavior that may have changed after the vendored revision.",
		"",
	)
	return strings.Join(sections, "\n")
}

func appendIndex(sections []string, source, file, title string) []string {
	lines := strings.Split(source, "\n")
	if lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	found := headings(lines)
	sections = append(sections,
		"## "+title,
		"",
		"Read `"+file+"` with `sed -n '<start>,<end>p'` using these ranges.",
		"",
		"| Lines | Section |",
		"| ---: | --- |",
	)
	for i, h := range found {
		end := len(lines)
		if i+1 < len(found) {
			end = found[i+1].line - 1
		}
		sections = append(sections, fmt.Sprintf("| %d–%d | %s%s |", h.line, end, strings.Repeat("↳ ", h.level-2), h.title))
	}
	return append(sections, "", "Use `rg -n '^##+ ' references/"+file+"` for direct heading lookup.", "")
}

func provenance(mixing, safe, licenseText string) string {
	sum := func(data string) string {
		digest := sha256.Sum256([]byte(data))
		return hex.EncodeToString(digest[:])
	}
	return "# Upstream provenance\n\n" +
		"The vendored Markdown files are deterministic agent-oriented renderings of:\n\n" +
		"- Project: Swift.org website\n" +
		"- Repository: https://github.com/" + repository + "\n" +
		"- Main guide path: `" + guide.path + "`\n" +
		"- Safe interoperability path: `" + safeInterop.path + "`\n" +
		"- Revision: `" + revision + "`\n" +
		"- Main guide SHA-256: `" + sum(mixing) + "`\n" +
		"- Safe interoperability SHA-256: `" + sum(safe) + "`\n" +
		"- License SHA-256: `" + sum(licenseText) + "`\n" +
		"- Main guide page: https://www.swift.org/documentation/cxx-interop/\n" +
		"- Safe interoperability page: https://www.swift.org/documentation/cxx-interop/safe-interop/\n\n" +
		"Collider preserves the upstream prose and examples and replaces only each site-only TOC placeholder block with the linked Markdown table of contents that it represents on Swift.org. The recorded guide hashes cover those rendered files. The upstream repository distributes the documentation under the Apache License, Version 2.0; the complete upstream license is preserved in `swift-org-license.txt`.\n"
}
