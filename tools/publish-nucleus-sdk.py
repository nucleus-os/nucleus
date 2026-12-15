#!/usr/bin/env python3
"""Publish one protected-main SDK release bundle to nucleus-os/nucleus-sdk.

The bundle is what `collider build sdk.release` exports:

    package/                              the generated SwiftPM package tree
    *.xcframework.zip                     public and private macOS frameworks
    NucleusSkiaLinux.artifactbundle.zip   the Linux Skia binary the manifest downloads
    docs.tar.gz                           the DocC site, its base path's version a placeholder
    release.json                          repository, binary release tag, each asset
                                          and its checksum, docs version placeholder

Publication is idempotent and ordered so a consumer never sees a version that
cannot resolve:

1. A tree identical to the latest version's publishes nothing.
2. The tree is committed on `main` and pushed.
3. Each asset gets a checksum-addressed release, reused across SDK versions.
4. Each asset is downloaded through its public URL and its checksum compared.
5. Only then is the annotated version tag `0.N.0` pushed.
6. The version's documentation joins the `gh-pages` branch, which GitHub
   Pages serves: the newest DOCS_KEPT versions' sites, a root page
   redirecting to the newest, and `.nojekyll`, as one commit with no
   history so the repository does not grow with every publication. A tree
   identical to the latest version's re-checks its documentation, so a
   publication whose pages push failed is repaired by the next run.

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
import tarfile
import tempfile
import urllib.request
from pathlib import Path

VERSION_TAG = re.compile(r"^0\.(\d+)\.0$")
DOCS_BRANCH = "gh-pages"
DOCS_KEPT = 5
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


def ensure_assets(record, bundle, target, token):
    repository = record["repository"]
    for asset in record["assets"]:
        name, tag = asset["name"], asset["tag"]
        result = gh("release", "view", tag, "--repo", repository,
                    "--json", "assets", token=token, capture=True, check=False)
        if result.returncode:
            gh("release", "create", tag, str(bundle / name), "--repo", repository,
               "--target", target, "--title", name, "--latest=false",
               "--notes", f"SHA-256 {asset['checksum']}", token=token)
        elif name not in {a["name"] for a in json.loads(result.stdout)["assets"]}:
            gh("release", "upload", tag, str(bundle / name), "--repo", repository, token=token)
        url = f"https://github.com/{repository}/releases/download/{tag}/{name}"
        with urllib.request.urlopen(url, timeout=600) as response:
            digest = hashlib.file_digest(response, "sha256").hexdigest()
        if digest != asset["checksum"]:
            raise SystemExit(f"{url} does not match checksum {asset['checksum']}")
        print(f"verified {name}")


def version_key(name):
    match = VERSION_TAG.match(name)
    return int(match.group(1)) if match else -1


def unpack_site(archive_path, destination):
    """Unpacks the site, accepting only plain files and directories inside it."""
    with tarfile.open(archive_path, "r:gz") as archive:
        members = archive.getmembers()
        for member in members:
            path = Path(member.name)
            if path.is_absolute() or ".." in path.parts or not (member.isfile() or member.isdir()):
                raise SystemExit(f"{archive_path} holds an unexpected entry: {member.name}")
        archive.extractall(destination, members=members)


def stamp_site(site, destination, placeholder, version):
    """Copies a site, filling the version into its HTML pages' base path."""
    shutil.copytree(site, destination, symlinks=True)
    for page in destination.rglob("*.html"):
        text = page.read_text(encoding="utf-8")
        if placeholder in text:
            page.write_text(text.replace(placeholder, version), encoding="utf-8")


def root_page(repository_name, versions):
    newest = versions[0]
    links = "\n".join(
        f'      <li><a href="{v}/documentation/">{v}</a></li>' for v in versions
    )
    return f"""<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8">
    <title>Nucleus SDK documentation</title>
    <meta http-equiv="refresh" content="0; url={newest}/documentation/">
    <link rel="canonical" href="/{repository_name}/{newest}/documentation/">
  </head>
  <body>
    <p>Nucleus SDK documentation. The newest version is
      <a href="{newest}/documentation/">{newest}</a>.</p>
    <ul>
{links}
    </ul>
  </body>
</html>
"""


def publish_docs(record, docs, version, remote, token):
    """Adds `version`'s site to the Pages branch, keeping the newest versions."""
    placeholder = record["docsVersionPlaceholder"]
    repository_name = record["repository"].split("/")[1]
    with tempfile.TemporaryDirectory() as work:
        pages = Repository(Path(work), remote, token)
        pages.git("init", "--quiet", f"--initial-branch={DOCS_BRANCH}")
        pages.git("remote", "add", "origin", remote)
        heads = pages.git("ls-remote", "--heads", "origin", DOCS_BRANCH, capture=True)
        previous = None
        if heads:
            pages.git("fetch", "--quiet", "--depth=1", "origin", f"+refs/heads/{DOCS_BRANCH}:refs/remotes/origin/{DOCS_BRANCH}")
            pages.git("checkout", "--quiet", f"origin/{DOCS_BRANCH}", "--", ".")
            previous = pages.git("rev-parse", f"origin/{DOCS_BRANCH}^{{tree}}", capture=True)
        root = Path(work)
        existing = sorted(
            (e.name for e in root.iterdir() if e.is_dir() and VERSION_TAG.match(e.name)),
            key=version_key, reverse=True,
        )
        kept = sorted(set(existing) | {version}, key=version_key, reverse=True)[:DOCS_KEPT]
        for name in existing:
            if name not in kept or name == version:
                shutil.rmtree(root / name)
        stamp_site(docs, root / version, placeholder, version)
        (root / "index.html").write_text(root_page(repository_name, kept))
        (root / ".nojekyll").write_text("")
        pages.git("add", "--all", "--force")
        staged = pages.git("write-tree", capture=True)
        if staged == previous:
            print(f"documentation for {version} already published")
            return
        tree = staged
        commit = pages.git(
            "commit-tree", tree, "-m", f"Nucleus SDK documentation {', '.join(kept)}", capture=True,
        )
        pages.git("push", "--quiet", f"--force-with-lease=refs/heads/{DOCS_BRANCH}:{heads.split()[0] if heads else ''}", "origin", f"{commit}:refs/heads/{DOCS_BRANCH}")
        print(f"published documentation for {', '.join(kept)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("bundle", type=Path, help="unpacked sdk.release output")
    parser.add_argument("--revision", required=True, help="the monorepo revision the bundle came from")
    parser.add_argument("--remote", default=None, help="SDK repository URL (defaults to release.json's)")
    parser.add_argument("--skip-releases", action="store_true", help="push git state only (tests)")
    options = parser.parse_args()

    if not re.fullmatch(r"[0-9a-f]{40}", options.revision):
        raise SystemExit("--revision must be a full commit hash")
    record = json.loads((options.bundle / "release.json").read_text())
    if record["repository"] != "nucleus-os/nucleus-sdk":
        raise SystemExit("unexpected SDK repository")
    if options.skip_releases != bool(options.remote) or (options.remote and not Path(options.remote).is_absolute()):
        raise SystemExit("git-only tests require an absolute local repository")
    package = options.bundle / "package"
    # Artifact transport has dropped hidden files before; the assembler
    # recorded what the package root holds, so a lost entry stops publication.
    missing = [name for name in record["packageEntries"] if not (package / name).exists()]
    if missing:
        raise SystemExit(f"the release bundle lost {', '.join(missing)} on the way here")
    docs_archive = options.bundle / "docs.tar.gz"
    for asset in record["assets"]:
        if not re.fullmatch(r"[A-Za-z0-9_]+\.(xcframework|artifactbundle)\.zip", asset["name"]):
            raise SystemExit("unexpected release asset name")
        if not re.fullmatch(r"[a-z0-9-]+", asset["tag"]):
            raise SystemExit("unexpected release asset tag")
        path = options.bundle / asset["name"]
        with path.open("rb") as file:
            digest = hashlib.sha256()
            for block in iter(lambda: file.read(1024 * 1024), b""):
                digest.update(block)
            if digest.hexdigest() != asset["checksum"]:
                raise SystemExit(f"{path} does not match release.json")
    token = "" if options.skip_releases else os.environ.get("GH_TOKEN", "")
    if not options.skip_releases and not token:
        raise SystemExit("GH_TOKEN is required")
    remote = options.remote or f"https://github.com/{record['repository']}.git"

    with tempfile.TemporaryDirectory() as unpacked, tempfile.TemporaryDirectory() as work:
        docs = Path(unpacked) / "site"
        docs.mkdir()
        unpack_site(docs_archive, docs)
        if not (docs / "documentation").is_dir():
            raise SystemExit(f"{docs_archive} holds no documentation site")
        repository = Repository(Path(work), remote, token)
        tags = repository.fetch()
        repository.replace_tree(package)
        latest = latest_version(tags)
        if latest and repository.tree_equals(latest):
            print(f"unchanged since {latest}; nothing to publish")
            publish_docs(record, docs, latest, remote, token)
            # A retry after a Pages failure must still run the consumers.
            if int(os.environ.get("GITHUB_RUN_ATTEMPT", "1")) > 1 and (output := os.environ.get("GITHUB_OUTPUT")):
                with open(output, "a") as handle:
                    handle.write(f"version={latest}\n")
            return
        version = next_version(tags)
        source = f"nucleus-os/nucleus@{options.revision}"
        repository.git("commit", "--quiet", "--allow-empty", "-m", f"Nucleus SDK {version}\n\nGenerated from {source}.")
        commit = repository.git("rev-parse", "HEAD", capture=True)
        repository.git("push", "--quiet", "origin", "HEAD:refs/heads/main")
        if not options.skip_releases:
            ensure_assets(record, options.bundle, commit, token)
        repository.git("tag", "--annotate", version, "-m", f"Nucleus SDK {version}\n\nGenerated from {source}.")
        repository.git("push", "--quiet", "origin", f"refs/tags/{version}")
        print(f"published {version} at {commit} from {source}")
        if output := os.environ.get("GITHUB_OUTPUT"):
            with open(output, "a") as handle:
                handle.write(f"version={version}\n")
        publish_docs(record, docs, version, remote, token)
        if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(summary, "a") as handle:
                handle.write(f"Published Nucleus SDK `{version}` from `{options.revision}`.\n")


if __name__ == "__main__":
    main()
