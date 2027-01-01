package main

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/spf13/cobra"
	"github.com/spf13/pflag"
)

// skillRoot is where the Collider skill lives in the checkout.
const skillRoot = ".agents/skills/collider"

// skillGuide is the skill's prose. The command reference beside it is
// rendered from the command tree, so the skill cannot describe a command or
// flag Collider does not have.
const skillGuide = `---
name: collider
description: Build, test, inspect, and operate the Bitmeadow repository with its Collider CLI. Use for Bitmeadow setup, builds and tests, task planning, run logs, generated sources, and cache maintenance.
---

# Use Collider

Read the repository ` + "`AGENTS.md`" + ` before changing code or running a workflow.

1. On a fresh clone, run ` + "`tools/collider setup --install`" + ` once. It checks the host against its declared role in ` + "`collider/roles.json`" + `, checks out the submodules builds read, installs the ` + "`collider`" + ` command in ` + "`~/.local/bin`" + `, and on Linux installs bubblewrap and the host packages that are missing. A Linux host installs no Swift toolchain, compiler or SDK: every Linux build runs in a root of pinned trees, which Collider assembles in the account from the files ` + "`collider/toolchain/linux-environment.lock.json`" + ` pins when a task first reads one. Afterwards run ` + "`collider`" + ` from anywhere inside the clone; it builds Collider from the checkout through Go's build cache. Never run the built executable under ` + "`.bitmeadow/bin`" + ` directly.
2. Each host builds its own role: macOS builds the macOS role, and Linux x86_64 builds the Linux and Android role. Tasks without a role run on either. A task another role owns is fetched by key from the attested product store that protected-main CI publishes; when no product exists yet, Collider waits for it with ` + "`--await`" + ` or says it is missing.
3. A Mac whose Xcode differs from its declared role builds under its own toolchain's keys and keeps those results in its local cache. A Linux host has no such difference in what it builds: the distribution and its packages are outside every root, and only a lane that runs on the host itself keys on the host packages it loads. ` + "`collider setup`" + ` shows each difference and each capability a host lacks. ` + "`collider toolchain PROGRAM`" + ` runs a program of the Swift toolchain the host builds with, such as ` + "`swift-format`" + `.
4. Use ` + "`collider plan`" + ` before an expensive build: it shows what would be fetched, reused, and executed, and why, without doing any of it.
5. Select the narrowest tasks that answer the question. Use ` + "`collider affected --debug`" + ` to preview debug selection. Run a named lane for its complete stress coverage.
6. Build actions run offline: a Linux action runs in a sandbox without network access, over its root's trees and the inputs it declares, and sees nothing else of the host. Acquisition owns downloads; never enable networking for a build.
7. Invoke Collider directly in the checkout. Keep its output and exit status intact. Use ` + "`collider runs`" + `, ` + "`collider logs`" + ` and ` + "`collider report`" + ` for follow-up instead of shell pipelines or wrapper scripts. Start with the log a failure names.
8. Inspect declared reach with ` + "`collider graph MODULE [DEPENDENCY] --platform TARGET`" + `. Ask why before guessing. ` + "`collider plan`" + ` names why each miss reuses nothing (absent, changed, evicted, untrusted) and the first inputs that changed; ` + "`collider explain PATTERN`" + ` follows a changed key through its producers to the sources, recipe files, arguments, and tools that changed first, and ` + "`--from`" + ` and ` + "`--to`" + ` compare two recorded runs or ` + "`--results`" + ` files. ` + "`collider report`" + ` accounts for a run's time: each kind of work, the actions by class, the critical path, and what an interrupted run left unknown; given several jobs' run records it joins them by the products they exchanged. When a test lane fails, ` + "`collider report --lanes`" + ` shows it beside every other execution of the same key, among local runs, the attempts of a hosted run, or a branch's retained runs: a failure and a pass under one key point at the lane or the machine, not at a change.
9. Protected-main CI is the full sweep. Scope local verification to the change with ` + "`collider test --changed`" + `, which runs the lanes that cover changed code and lists those it leaves out; ` + "`collider affected`" + ` shows the same choice without running a test. Add ` + "`--debug`" + ` while iterating: without optimization an edit compiles several times sooner. Leave it out for a lane that measures time, allocations or frames. Push, read the CI result, and say which tests the local run covered.
10. Iterate on Collider itself with ` + "`collider --go-tool test ./...`" + ` from ` + "`collider/`" + `, which runs Collider's Go tests with the pinned Go toolchain.

Read [references/commands.md](references/commands.md) for exact command, argument, and flag syntax. It is rendered from Collider's command tree.

Regenerate this skill after changing a command or flag:

` + "```sh" + `
collider generate collider-skill
` + "```" + `

Do not edit the files under ` + "`.agents/skills/collider`" + ` by hand. Change ` + "`collider/cmd/collider/skill.go`" + ` or the commands and regenerate them; ` + "`go test`" + ` fails while they differ.
`

const skillAgent = `interface:
  display_name: "Collider"
  short_description: "Build, test, and operate Bitmeadow with Collider"
  default_prompt: "Use $collider to build or test the appropriate Bitmeadow component."
`

// renderSkill renders the Collider skill's files, by path under skillRoot,
// from root's command tree.
func renderSkill(root *cobra.Command) map[string][]byte {
	var reference bytes.Buffer
	reference.WriteString("# Collider command reference\n\nRendered from Collider's command tree by `collider generate collider-skill`. Do not edit this file by hand.\n")
	var visit func(*cobra.Command)
	visit = func(command *cobra.Command) {
		if command.Hidden || command.Name() == "help" {
			return
		}
		fmt.Fprintf(&reference, "\n## `%s`\n\n", command.CommandPath())
		description := strings.TrimSpace(command.Long)
		if description == "" {
			description = command.Short
		}
		if description != "" {
			fmt.Fprintf(&reference, "%s\n\n", description)
		}
		if command.Runnable() {
			fmt.Fprintf(&reference, "Usage: `%s`\n\n", command.UseLine())
		}
		var flags []string
		command.NonInheritedFlags().VisitAll(func(flag *pflag.Flag) {
			if flag.Hidden || flag.Name == "help" {
				return
			}
			name := "`--" + flag.Name + "`"
			if flag.Shorthand != "" {
				name = "`-" + flag.Shorthand + "`, " + name
			}
			line := "- " + name
			if kind := flag.Value.Type(); kind != "bool" {
				line += " `<" + kind + ">`"
			}
			line += ": " + flag.Usage
			if flag.DefValue != "" && flag.DefValue != "false" && flag.DefValue != "[]" && flag.DefValue != "0" {
				line += " (default `" + flag.DefValue + "`)"
			}
			flags = append(flags, line)
		})
		if len(flags) > 0 {
			fmt.Fprintf(&reference, "Flags:\n\n%s\n\n", strings.Join(flags, "\n"))
		}
		var children []string
		for _, child := range command.Commands() {
			if !child.Hidden && child.Name() != "help" {
				children = append(children, "- `"+child.Name()+"`: "+child.Short)
			}
		}
		if len(children) > 0 {
			fmt.Fprintf(&reference, "Subcommands:\n\n%s\n\n", strings.Join(children, "\n"))
		}
		for _, child := range command.Commands() {
			visit(child)
		}
	}
	visit(root)
	return map[string][]byte{
		"SKILL.md":               []byte(skillGuide),
		"agents/openai.yaml":     []byte(skillAgent),
		"references/commands.md": bytes.TrimRight(bytes.ReplaceAll(reference.Bytes(), []byte("\n\n\n"), []byte("\n\n")), "\n"),
	}
}

// writeSkill makes the skill directory hold exactly the rendered files.
func writeSkill(workspace string, files map[string][]byte) error {
	directory := filepath.Join(workspace, skillRoot)
	var existing []string
	err := filepath.WalkDir(directory, func(path string, entry os.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		relative, err := filepath.Rel(directory, path)
		existing = append(existing, relative)
		return err
	})
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	for _, path := range existing {
		if _, ok := files[filepath.ToSlash(path)]; !ok {
			if err := os.Remove(filepath.Join(directory, path)); err != nil {
				return err
			}
		}
	}
	paths := make([]string, 0, len(files))
	for path := range files {
		paths = append(paths, path)
	}
	slices.Sort(paths)
	for _, path := range paths {
		target := filepath.Join(directory, filepath.FromSlash(path))
		if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
			return err
		}
		if err := os.WriteFile(target, append(bytes.TrimRight(files[path], "\n"), '\n'), 0o644); err != nil {
			return err
		}
	}
	return nil
}
