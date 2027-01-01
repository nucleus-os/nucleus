// Package ninja builds the Ninja that runs a generated build inside the
// Windows role's sandbox. That sandbox is an AppContainer, which may create a
// named pipe only below \\.\pipe\LOCAL\, and Ninja's releases name their
// pipes elsewhere, so the role builds Bitmeadow's fork from its pinned gitlink.
package ninja

import (
	"context"
	"fmt"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
)

// Gitlink pins the fork's commit.
const Gitlink = "third-party/ninja"

// Remote holds the fork.
const Remote = "https://github.com/bitmeadowhq/ninja.git"

// Executable is the program Build writes.
const Executable = "ninja.exe"

// sources are the files Ninja's configure.py compiles for Windows with an
// MSVC-compatible compiler.
var sources = []string{
	"build.cc", "build_log.cc", "clean.cc", "clparser.cc", "debug_flags.cc",
	"depfile_parser.cc", "deps_log.cc", "disk_interface.cc", "dyndep.cc",
	"dyndep_parser.cc", "edit_distance.cc", "elide_middle.cc", "eval_env.cc",
	"graph.cc", "graphviz.cc", "jobserver.cc", "json.cc", "lexer.cc",
	"line_printer.cc", "manifest_parser.cc", "metrics.cc", "missing_deps.cc",
	"parser.cc", "real_command_runner.cc", "state.cc", "status_printer.cc",
	"string_piece_util.cc", "util.cc", "version.cc",
	"subprocess-win32.cc", "includes_normalize-win32.cc", "jobserver-win32.cc",
	"msvc_helper-win32.cc", "msvc_helper_main-win32.cc", "minidump-win32.cc",
	"getopt.c", "ninja.cc",
}

// Commit returns the commit sources pin at Gitlink.
func Commit(sources []identity.Source) (string, error) {
	for _, source := range sources {
		if source.Path == Gitlink && source.Mode == "160000" {
			return source.Object, nil
		}
	}
	return "", fmt.Errorf("%s is not a pinned gitlink", Gitlink)
}

// Stage exports the pinned commit's sources into destination.
func Stage(ctx context.Context, commit, destination string) error {
	return acquire.ExportCommit(ctx, Remote, commit, destination)
}

// Arguments are clang-cl's arguments that compile the sources staged in
// source and link them into executable, run from a directory that takes
// the objects. They follow configure.py's release flags, less its debug
// information, and ask the linker for a reproducible image.
func Arguments(source, executable string) []string {
	arguments := []string{
		"/nologo", "/utf-8", "/O2", "/DNDEBUG", "/GR-", "/Zc:__cplusplus",
		"/DNOMINMAX", "/D_CRT_SECURE_NO_WARNINGS", "/D_HAS_EXCEPTIONS=0",
		"-fuse-ld=lld", "/Fe" + executable,
	}
	for _, name := range sources {
		arguments = append(arguments, filepath.Join(source, "src", name))
	}
	return append(arguments, "/link", "/Brepro")
}
