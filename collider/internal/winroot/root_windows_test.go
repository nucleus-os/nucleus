package winroot

import (
	"bytes"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

func TestMain(m *testing.M) {
	if len(os.Args) > 1 && os.Args[1] == process.ContainerArgument {
		status, err := process.RunContained(os.Args[2:])
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(127)
		}
		os.Exit(status)
	}
	os.Exit(m.Run())
}

// installed is the role's trees on this host. A hosted runner holds them, so
// there their absence is a failure.
func installed(t *testing.T) (Installation, role.Baseline) {
	t.Helper()
	baseline, err := role.Load(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	installation, err := Locate(baseline)
	for _, tool := range Tools {
		err = errors.Join(err, installation.Held(tool))
	}
	if err != nil && os.Getenv("GITHUB_ACTIONS") != "true" {
		t.Skip(err)
	}
	if err != nil {
		t.Fatal(err)
	}
	return installation, baseline
}

func TestNativeWindowsFrontend(t *testing.T) {
	installation, _ := installed(t)
	compareFrontends(t, func(t *testing.T, dir string) compilerProbe {
		root, env, err := installation.Action(dir)
		if err != nil {
			t.Fatal(err)
		}
		return compilerProbe{
			command: process.Command{Root: root, Isolated: true, Env: env, Dir: dir},
			tool:    installation.Tool, layout: installation.Layout(), maps: installation.SwiftMap(),
		}
	})
}

func TestTheHostHoldsWhatTheRoleDeclares(t *testing.T) {
	installation, baseline := installed(t)
	// Setup has already hashed the installed trees on this runner. Observe
	// checks the file inventory, sizes and timestamps before reusing a digest.
	account, err := cache.Root()
	if err != nil {
		t.Fatal(err)
	}
	if found := System(); found != baseline.Windows.System {
		t.Errorf("the system is %s, declared %s", found, baseline.Windows.System)
	}
	for _, tool := range Tools {
		declared, err := baseline.Tool(tool)
		if err != nil {
			t.Fatal(err)
		}
		found, err := installation.Observe(tool, filepath.Join(account, Records))
		if err != nil || found != declared {
			t.Errorf("%s is %s, declared %s (%v)", tool, found, declared, err)
		}
	}
}

// A program of Swift and C++ over the C++ standard library, each calling the
// other's language, with Foundation beside them.
var program = map[string]string{
	"Text/include/module.modulemap": "module Text { header \"text.hpp\" requires cplusplus export * }\n",
	"Text/include/text.hpp": `#pragma once
#include <string>
#include <vector>
std::string joined(const std::vector<std::string> &words);
std::vector<std::string> words();
`,
	"Text/text.cpp": `#include "text.hpp"
#include <algorithm>
#include <stdexcept>
std::vector<std::string> words() { return {"swift", "and", "c++"}; }
std::string joined(const std::vector<std::string> &words) {
  std::string all;
  try {
    for (const auto &word : words) all += (all.empty() ? "" : " ") + word;
    throw std::runtime_error(all);
  } catch (const std::exception &caught) {
    return caught.what();
  }
}
`,
	"main.swift": `import CxxStdlib
import Foundation
import Text
print(String(joined(words())), Data([1, 2, 3]).base64EncodedString())
`,
}

// build compiles and runs the program in an action's directory and returns
// what the products hold and what it wrote.
func build(t *testing.T, installation Installation, directory string) (map[string][]byte, string) {
	t.Helper()
	root, environment, err := installation.Action(directory)
	if err != nil {
		t.Fatal(err)
	}
	for name, body := range program {
		path := filepath.Join(directory, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
	}
	run := func(path string, arguments ...string) string {
		t.Helper()
		output, err := process.Command{Path: path, Args: arguments, Dir: directory, Env: environment, Isolated: true, Root: root}.Exec().CombinedOutput()
		if err != nil {
			t.Fatalf("%s: %v\n%s", filepath.Base(path), err, output)
		}
		return strings.TrimSpace(string(output))
	}
	clang := append(installation.Layout().ClangFlags(), installation.ClangReproducible(directory, directory)...)
	run(installation.Tool("clang++"), append(clang, "-c", "-std=c++20", "-O2", "-I", "Text/include", "Text/text.cpp", "-o", "text.obj")...)
	swift := append(installation.Layout().SwiftFlags(), installation.SwiftReproducible(directory, directory)...)
	run(installation.Tool("swiftc"), append(swift, "-c", "-O", "-wmo", "-cxx-interoperability-mode=default",
		"-I", "Text/include", "-module-name", "main", "main.swift", "-o", "main.obj")...)
	link := append(installation.Layout().SwiftFlags(), installation.LinkReproducible()...)
	run(installation.Tool("swiftc"), append(link, "main.obj", "text.obj", "-o", "main.exe")...)
	products := map[string][]byte{}
	for _, name := range []string{"text.obj", "main.obj", "main.exe"} {
		if products[name], err = os.ReadFile(filepath.Join(directory, name)); err != nil {
			t.Fatal(err)
		}
	}
	return products, run(filepath.Join(directory, "main.exe"))
}

func TestAnActionBuildsTheSameBytesWhereverItRuns(t *testing.T) {
	installation, _ := installed(t)
	first, output := build(t, installation, filepath.Join(t.TempDir(), "one"))
	if want := "swift and c++ AQID"; output != want {
		t.Errorf("the program wrote %q, want %q", output, want)
	}
	second, _ := build(t, installation, filepath.Join(t.TempDir(), "another place"))
	for _, name := range slices.Sorted(maps.Keys(first)) {
		if bytes.Contains(first[name], []byte(installation.Swift)) || bytes.Contains(first[name], []byte(filepath.ToSlash(installation.Swift))) {
			t.Errorf("%s embeds the location of the Swift installation", name)
		}
		if !bytes.Equal(first[name], second[name]) {
			at := 0
			for at < min(len(first[name]), len(second[name])) && first[name][at] == second[name][at] {
				at++
			}
			around := func(data []byte) []byte { return data[max(0, at-60):min(len(data), at+60)] }
			t.Errorf("%s differs at %d of %d and %d:\n%q\n%q", name, at, len(first[name]), len(second[name]), around(first[name]), around(second[name]))
		}
	}
}
