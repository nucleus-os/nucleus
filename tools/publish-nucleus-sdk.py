#!/usr/bin/env python3
"""Publish one protected-main macOS SDK release bundle to nucleus-os/nucleus-sdk.

The bundle is what `collider package macos-sdk` copies out of the build store:

    package/                      the generated SwiftPM package tree
    NucleusSkia.xcframework.zip   the Skia binary the manifest downloads
    release.json                  repository, binary release tag, asset, checksum

Publication is idempotent and ordered so a consumer never sees a version that
cannot resolve:

1. A tree identical to the latest version's publishes nothing.
2. The tree is committed on `main` and pushed.
3. The Skia release named in release.json is created if it does not exist.
   Releases are keyed by the zip's checksum, so versions built from the same
   Skia share one asset.
4. The asset is downloaded through its public URL and its checksum compared.
5. Only then is the annotated version tag `0.N.0` pushed.

Git and the GitHub CLI authenticate with GH_TOKEN, a token scoped to the SDK
repository. The token never enters a URL, the git configuration on disk, or
the log.
"""

import argparse
import base64
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

VERSION_TAG = re.compile(r"^0\.(\d+)\.0$")
COMMITTER = {
    "GIT_AUTHOR_NAME": "Nucleus SDK",
    "GIT_AUTHOR_EMAIL": "sdk@nucleus-os.org",
    "GIT_COMMITTER_NAME": "Nucleus SDK",
    "GIT_COMMITTER_EMAIL": "sdk@nucleus-os.org",
}


def run(*args, cwd=None, env=None, capture=False):
    result = subprocess.run(
        args,
        cwd=cwd,
        env={**os.environ, **(env or {})},
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture else None,
    )
    return result.stdout.strip() if capture else None


def next_version(tags):
    numbers = [int(m.group(1)) for t in tags if (m := VERSION_TAG.match(t))]
    return f"0.{max(numbers, default=0) + 1}.0"


def latest_version(tags):
    numbered = [(int(m.group(1)), t) for t in tags if (m := VERSION_TAG.match(t))]
    return max(numbered)[1] if numbered else None


class Repository:
    def __init__(self, path, remote, token):
        self.path = path
        self.remote = remote
        self.env = dict(COMMITTER, GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0")
        if token:
            credential = base64.b64encode(f"x-access-token:{token}".encode()).decode()
            # Passed per command through the environment, so it is never
            # written to .git/config and never appears in an argument list.
            self.env.update(
                GIT_CONFIG_COUNT="1",
                GIT_CONFIG_KEY_0="http.https://github.com/.extraheader",
                GIT_CONFIG_VALUE_0=f"AUTHORIZATION: basic {credential}",
            )

    def git(self, *args, capture=False):
        return run("git", *args, cwd=self.path, env=self.env, capture=capture)

    def fetch(self):
        self.git("init", "--quiet", "--initial-branch=main")
        self.git("remote", "add", "origin", self.remote)
        self.git("fetch", "--quiet", "--tags", "origin", "+refs/heads/*:refs/remotes/origin/*")
        heads = self.git("for-each-ref", "--format=%(refname)", "refs/remotes/origin/main", capture=True)
        if heads:
            self.git("checkout", "--quiet", "-B", "main", "origin/main")
        tags = self.git("tag", "--list", capture=True)
        return tags.split() if tags else []

    def replace_tree(self, package):
        for entry in self.path.iterdir():
            if entry.name == ".git":
                continue
            shutil.rmtree(entry) if entry.is_dir() and not entry.is_symlink() else entry.unlink()
        shutil.copytree(package, self.path, dirs_exist_ok=True, symlinks=True)
        self.git("add", "--all", "--force")

    def tree_equals(self, tag):
        staged = self.git("write-tree", capture=True)
        published = self.git("rev-parse", f"{tag}^{{tree}}", capture=True)
        return staged == published


def gh(*args, token, capture=False, check=True):
    result = subprocess.run(
        ("gh", *args),
        env={**os.environ, "GH_TOKEN": token},
        text=True,
        stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )
    if check and result.returncode != 0:
        sys.stderr.write(result.stderr)
        raise subprocess.CalledProcessError(result.returncode, ("gh", *args))
    return result


def ensure_binary_release(record, zip_path, target, token):
    repository, tag = record["repository"], record["binaryTag"]
    if gh("release", "view", tag, "--repo", repository, token=token, check=False).returncode == 0:
        print(f"Skia release {tag} already published")
        return
    gh(
        "release", "create", tag, str(zip_path),
        "--repo", repository,
        "--target", target,
        "--title", f"NucleusSkia {record['checksum'][:16]}",
        "--notes", f"NucleusSkia.xcframework for every SDK version whose manifest names checksum {record['checksum']}.",
        token=token,
    )
    print(f"published Skia release {tag}")


def verify_asset(record):
    url = (
        f"https://github.com/{record['repository']}/releases/download/"
        f"{record['binaryTag']}/{record['asset']}"
    )
    digest = hashlib.sha256()
    with urllib.request.urlopen(url, timeout=300) as response:
        while chunk := response.read(1 << 20):
            digest.update(chunk)
    if digest.hexdigest() != record["checksum"]:
        raise SystemExit(f"{url} does not match checksum {record['checksum']}")
    print(f"verified {url}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("bundle", type=Path, help="directory collider package macos-sdk wrote")
    parser.add_argument("--revision", required=True, help="the monorepo revision the bundle came from")
    parser.add_argument("--remote", default=None, help="SDK repository URL (defaults to release.json's)")
    parser.add_argument("--skip-releases", action="store_true", help="push git state only (tests)")
    options = parser.parse_args()

    if not re.fullmatch(r"[0-9a-f]{40}", options.revision):
        raise SystemExit("--revision must be a full commit hash")
    record = json.loads((options.bundle / "release.json").read_text())
    package = options.bundle / "package"
    zip_path = options.bundle / record["asset"]
    if hashlib.sha256(zip_path.read_bytes()).hexdigest() != record["checksum"]:
        raise SystemExit(f"{zip_path} does not match release.json")
    token = os.environ.get("GH_TOKEN", "")
    if not options.skip_releases and not token:
        raise SystemExit("GH_TOKEN is required")
    remote = options.remote or f"https://github.com/{record['repository']}.git"

    with tempfile.TemporaryDirectory() as work:
        repository = Repository(Path(work), remote, token)
        tags = repository.fetch()
        repository.replace_tree(package)
        latest = latest_version(tags)
        if latest and repository.tree_equals(latest):
            print(f"unchanged since {latest}; nothing to publish")
            return
        version = next_version(tags)
        source = f"nucleus-os/nucleus@{options.revision}"
        repository.git("commit", "--quiet", "--allow-empty", "-m", f"Nucleus SDK {version}\n\nGenerated from {source}.")
        commit = repository.git("rev-parse", "HEAD", capture=True)
        repository.git("push", "--quiet", "origin", "HEAD:refs/heads/main")
        if not options.skip_releases:
            ensure_binary_release(record, zip_path, commit, token)
            verify_asset(record)
        repository.git("tag", "--annotate", version, "-m", f"Nucleus SDK {version}\n\nGenerated from {source}.")
        repository.git("push", "--quiet", "origin", f"refs/tags/{version}")
        print(f"published {version} at {commit} from {source}")
        if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(summary, "a") as handle:
                handle.write(f"Published Nucleus SDK `{version}` from `{options.revision}`.\n")


if __name__ == "__main__":
    main()
