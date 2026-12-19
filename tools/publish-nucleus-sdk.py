#!/usr/bin/env python3
"""Publish one protected-main SDK release archive to nucleus-os/nucleus-sdk.

The archive is what `collider build sdk.release` exports, and it must be the
bytes `--digest sha256:HEX` names, which is the digest the release's
qualification records:

    package/                              the generated SwiftPM package tree
    *.xcframework.zip                     public and private macOS frameworks
    NucleusSkiaLinux.artifactbundle.zip   the Linux Skia binary the manifest downloads
    docs.tar.gz                           the DocC site, its base path's version a placeholder
    release.json                          repository, binary release tag, each asset
                                          and its checksum, docs version placeholder

Publication is idempotent and ordered so a consumer never sees a version that
cannot resolve:

1. A tree identical to the latest version's publishes no version: that
   version is the release's.
2. The tree is committed on `main` and pushed.
3. Each platform's assets have one pre-release, whose tag their checksums
   name. The platform's package published it first, and the version's
   manifest downloads from it.
4. Each asset is downloaded through its public URL and its checksum compared.
   The URL of a release published a moment ago may not answer yet, so a
   missing asset is asked for again for up to a minute.
5. Only then is the annotated version tag pushed. `--changes` names what
   `collider ci changes` found the release to change of the newest version:
   the tag is `0.N+1.0` when it breaks anything and `0.N.P+1` when it does
   not. Its message lists the breaks and the commits, and names the source
   revision and the release digest. A comparison made with any other version
   publishes nothing.
6. The version's documentation joins the `gh-pages` branch, which GitHub
   Pages serves: the newest DOCS_KEPT versions' sites, a root page
   redirecting to the newest, and `.nojekyll`, as one commit with no
   history so the repository does not grow with every publication.
7. The version's GitHub release shows the tag's message as its notes and
   carries every platform's assets. Nothing resolves through it.

A tree identical to the latest version's goes through the documentation and
the GitHub release again, so a publication that stopped after its tag is
completed by the next run.

Either way the step's outputs name the version that exposes the release and
the commit it resolves to, so what follows can exercise and record it: a
release whose tree an earlier publication already exposed is reconciled
with that version.

With `--platform TARGET` the archive is instead what
`collider build sdk.package.<os>` exports for one target, and it is
published as that target's own package, apart from every version:

1. The archive must be the bytes the digest names.
2. Its assets get their one pre-release and are verified through their public
   URLs, as above.
3. Only then is the annotated tag `platform/TARGET/HEX` pushed. It points at
   a commit that holds the package tree alone, and its message names the
   target, the package digest and the source revision. An application for
   that one platform pins the commit by revision. The commit's parent is the
   tip of `main`, which it never joins: the publisher's token cannot create
   or change a workflow, and the package's workflow file is new in a commit
   without a parent, where a child of `main` leaves it as it found it.
4. A tag that already exists is never moved. One that holds the same tree is
   the publication, so a retry and a later revision that assembles the same
   bytes publish nothing. One that holds another tree fails the publication.

A platform package touches no branch, no version tag and no documentation,
so version resolution and the default branch stay with the versions.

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
import time
import urllib.error
import urllib.request
from pathlib import Path

VERSION_TAG = re.compile(r"^0\.(\d+)\.(\d+)$")
PLATFORM_TARGETS = ("linux-x86_64", "macos-arm64")
ARCHIVE_DIGEST = re.compile(r"^sha256:([0-9a-f]{64})$")
DOCS_BRANCH = "gh-pages"
DOCS_KEPT = 5
ASSET_WAIT = 60
# GitHub refuses release notes of more than 125,000 characters.
LISTED = 400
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


def sha256(stream):
    """Returns the hex SHA-256 of what remains of a binary stream.

    Collider's tests run this script on a Mac under Xcode's Python, which
    is older than `hashlib.file_digest`.
    """
    digest = hashlib.sha256()
    while chunk := stream.read(1 << 20):
        digest.update(chunk)
    return digest.hexdigest()


def version_key(name):
    match = VERSION_TAG.match(name)
    return tuple(int(number) for number in match.groups()) if match else (-1, -1)


def latest_version(tags):
    return max((tag for tag in tags if VERSION_TAG.match(tag)), key=version_key, default=None)


def next_version(latest, breaks):
    """Numbers the version after `latest`: a new minor when it breaks anything."""
    if latest is None:
        return "0.1.0"
    minor, patch = version_key(latest)
    return f"0.{minor + 1}.0" if breaks else f"0.{minor}.{patch + 1}"


def load_changes(path, latest):
    """Reads the breaks and commits, which must be told from `latest`."""
    comparison = json.loads(path.read_text())
    follows = comparison["follows"]
    if follows != (latest or ""):
        raise SystemExit(f"the release was compared with {follows or 'no version'}, and the newest is {latest or 'none'}")
    breaks = comparison["breaks"]
    commits = [f"{commit['title']} (nucleus-os/nucleus@{commit['revision'][:12]})" for commit in comparison["commits"]]
    if not all(isinstance(entry, str) and entry.isprintable() for entry in breaks + commits):
        raise SystemExit(f"{path} lists no changes as collider ci changes writes them")
    return breaks, commits


def listing(title, entries):
    """Renders a titled list, or nothing for no entries."""
    if not entries:
        return ""
    lines = [f"- {entry}" for entry in entries[:LISTED]]
    if len(entries) > LISTED:
        lines.append(f"- and {len(entries) - LISTED} more")
    return "\n".join([f"{title}:", "", *lines, "", ""])


def release_notes(record, version, message):
    """Renders a version's tag message as its GitHub release's notes.

    A declaration or a commit title is plain text: what Markdown would take
    for HTML or emphasis is escaped, and an attribute such as `@MainActor`
    must not notify the account of that name.
    """
    def literal(match):
        text = match.group()
        return text if text[0] == "`" else f"`{text}`" if text[0] == "@" else f"\\{text}"

    body = re.sub(r"`[^`\n]*`|(?<!\w)@[\w.]+|[<*_]", literal, message.partition("\n\n")[2])
    url = f"https://github.com/{record['repository']}"
    return (f"```swift\n.package(url: \"{url}\", .upToNextMinor(from: \"{version}\"))\n```\n\n{body}\n\n"
            "SwiftPM downloads the binaries an application needs. They are attached here for reference.\n")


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


def served(url):
    """Returns the hex SHA-256 of what a release asset's public address serves.

    The address answers 404 for a moment after its release is published,
    whichever publisher created it, so a missing asset is asked for again
    until ASSET_WAIT seconds have passed. Any other answer fails at once.
    """
    deadline = time.monotonic() + ASSET_WAIT
    while True:
        try:
            with urllib.request.urlopen(url, timeout=600) as response:
                return sha256(response)
        except urllib.error.HTTPError as error:
            if error.code != 404 or time.monotonic() >= deadline:
                raise
        time.sleep(1)


def ensure_release(repository, tag, files, described, token):
    """Publishes `tag`'s release with every file.

    GitHub's client uploads the files to a draft and then publishes it. A
    publisher that stopped between leaves the draft, and this completes it.
    Deliveries take turns, so no other publisher is at work on the release.
    """
    result = gh("release", "view", tag, "--repo", repository, "--json", "assets,isDraft", token=token, capture=True, check=False)
    if result.returncode:
        gh("release", "create", tag, *map(str, files), "--repo", repository, *described, token=token)
        return
    release = json.loads(result.stdout)
    names = {asset["name"] for asset in release["assets"]}
    if missing := [str(file) for file in files if file.name not in names]:
        gh("release", "upload", tag, *missing, "--repo", repository, token=token)
    if release["isDraft"]:
        gh("release", "edit", tag, "--draft=false", "--repo", repository, token=token)


def ensure_assets(record, bundle, target, token):
    """Gives each platform's assets their one pre-release and verifies every download.

    `target` is the commit a new release's tag points at; without one it is
    the default branch.
    """
    repository = record["repository"]
    tags = {}
    for asset in record["assets"]:
        tags.setdefault(asset["tag"], []).append(asset)
    for tag, assets in tags.items():
        platform = {"linux": "Linux", "macos": "macOS"}[tag.split("-")[1]]
        notes = (f"What SwiftPM downloads for {platform}. Platform packages and versions refer to these files. "
                 "The versions are the releases to read.")
        ensure_release(
            repository, tag, [bundle / asset["name"] for asset in assets],
            (*(("--target", target) if target else ()), "--title", f"{platform} binaries {tag.split('-')[2][:12]}",
             "--prerelease", "--notes", notes), token)
        for asset in assets:
            url = f"https://github.com/{repository}/releases/download/{tag}/{asset['name']}"
            if served(url) != asset["checksum"]:
                raise SystemExit(f"{url} does not match checksum {asset['checksum']}")
            print(f"verified {asset['name']}")


def ensure_version_release(record, bundle, version, message, token):
    """Publishes the version's own release: its notes, and every platform's assets."""
    ensure_release(
        record["repository"], version, [bundle / asset["name"] for asset in record["assets"]],
        ("--verify-tag", "--title", f"Nucleus SDK {version}", "--latest", "--notes", release_notes(record, version, message)), token)


def unpack(archive_path, destination, mode):
    """Unpacks an archive, accepting only plain files and directories inside it."""
    with tarfile.open(archive_path, mode) as archive:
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


def load_record(bundle):
    """Reads an unpacked bundle's record and checks the bundle against it."""
    record = json.loads((bundle / "release.json").read_text())
    if record["repository"] != "nucleus-os/nucleus-sdk":
        raise SystemExit("unexpected SDK repository")
    package = bundle / "package"
    # Artifact transport has dropped hidden files before; the assembler
    # recorded what the package root holds, so a lost entry stops publication.
    missing = [name for name in record["packageEntries"] if not (package / name).exists()]
    if missing:
        raise SystemExit(f"the release bundle lost {', '.join(missing)} on the way here")
    for asset in record["assets"]:
        if not re.fullmatch(r"[A-Za-z0-9_]+\.(xcframework|artifactbundle)\.zip", asset["name"]):
            raise SystemExit("unexpected release asset name")
        if not re.fullmatch(r"binaries-(linux|macos)-[0-9a-f]{64}", asset["tag"]):
            raise SystemExit("unexpected release asset tag")
        path = bundle / asset["name"]
        with path.open("rb") as file:
            if sha256(file) != asset["checksum"]:
                raise SystemExit(f"{path} does not match release.json")
    return record


def named_archive(options):
    """Requires the archive to be the bytes `--digest` names, and returns the digest's hex."""
    named = ARCHIVE_DIGEST.fullmatch(options.digest or "")
    if not named:
        raise SystemExit("--digest must be sha256: and 64 hexadecimal digits")
    if not options.bundle.is_file():
        raise SystemExit("a release is published from the archive Collider exported")
    with options.bundle.open("rb") as file:
        if sha256(file) != named.group(1):
            raise SystemExit(f"{options.bundle} is not the archive {options.digest}")
    return named.group(1)


def publish_platform(options, token):
    """Publishes one target's package as `platform/TARGET/HEX`, never moving it."""
    target = options.platform
    if target not in PLATFORM_TARGETS:
        raise SystemExit(f"no platform package is published for {target}")
    tag = f"platform/{target}/{named_archive(options)}"
    source = f"nucleus-os/nucleus@{options.revision}"
    with tempfile.TemporaryDirectory() as unpacked, tempfile.TemporaryDirectory() as work:
        bundle = Path(unpacked)
        unpack(options.bundle, bundle, "r:")
        record = load_record(bundle)
        remote = options.remote or f"https://github.com/{record['repository']}.git"
        repository = Repository(Path(work), remote, token)
        tags = repository.fetch()
        repository.replace_tree(bundle / "package")
        tree = repository.git("write-tree", capture=True)

        def published():
            """The commit the public tag names, once it holds this tree."""
            if repository.git("rev-parse", f"{tag}^{{tree}}", capture=True) != tree:
                raise SystemExit(f"{tag} is published with another tree; a published reference never moves")
            return repository.git("rev-parse", f"{tag}^{{commit}}", capture=True)

        # A new tag's assets resolve before the tag exists, and an existing
        # tag's are verified again: its publisher may have stopped between.
        if not options.skip_releases:
            ensure_assets(record, bundle, None, token)
        if tag in tags:
            commit, state = published(), "already published"
        else:
            message = f"Nucleus SDK for {target}\n\nTarget: {target}\nPackage: {options.digest}\nSource: {source}"
            main = repository.git("for-each-ref", "--format=%(objectname)", "refs/remotes/origin/main", capture=True)
            commit = repository.git("commit-tree", tree, *(("-p", main) if main else ()), "-m", message, capture=True)
            repository.git("tag", "--annotate", tag, commit, "-m", message)
            try:
                repository.git("push", "--quiet", "origin", f"refs/tags/{tag}")
                state = "published"
            except subprocess.CalledProcessError:
                # Another publisher exposed the tag first. Theirs stands, and
                # it is this publication only when it holds the same tree.
                repository.git("tag", "--delete", tag)
                repository.git("fetch", "--quiet", "origin", f"+refs/tags/{tag}:refs/tags/{tag}")
                commit, state = published(), "already published"
        print(f"{state} {tag} at {commit} from {source}")
        if output := os.environ.get("GITHUB_OUTPUT"):
            with open(output, "a") as handle:
                handle.write(f"commit={commit}\ntag={tag}\n")
        if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(summary, "a") as handle:
                handle.write(
                    f"The Nucleus SDK package for `{target}` is {state} as `{tag}` from `{options.revision}`. "
                    f"Pin it with `.package(url: \"https://github.com/{record['repository']}\", revision: \"{commit}\")`.\n")


def publish_version(options, token):
    """Publishes the release for every platform as the next version."""
    named_archive(options)
    source = f"nucleus-os/nucleus@{options.revision}"
    with tempfile.TemporaryDirectory() as unpacked, tempfile.TemporaryDirectory() as work:
        bundle = Path(unpacked) / "release"
        bundle.mkdir()
        unpack(options.bundle, bundle, "r:")
        record = load_record(bundle)
        remote = options.remote or f"https://github.com/{record['repository']}.git"
        docs_archive = bundle / "docs.tar.gz"
        if not docs_archive.is_file():
            raise SystemExit("the release carries no documentation")
        docs = Path(unpacked) / "site"
        docs.mkdir()
        unpack(docs_archive, docs, "r:gz")
        if not (docs / "documentation").is_dir():
            raise SystemExit("the release's documentation holds no site")
        repository = Repository(Path(work), remote, token)
        tags = repository.fetch()
        repository.replace_tree(bundle / "package")
        latest = latest_version(tags)
        if latest and repository.tree_equals(latest):
            # The latest version already exposes this tree: an earlier
            # publication of the same package, complete or interrupted
            # after its tag. It is this release's version.
            version, state = latest, "unchanged since"
            commit = repository.git("rev-parse", f"{latest}^{{commit}}", capture=True)
            if not options.skip_releases:
                ensure_assets(record, bundle, commit, token)
        else:
            breaks, commits = load_changes(options.changes, latest)
            version, state = next_version(latest, breaks), "published"
            message = (f"Nucleus SDK {version}\n\n" + listing(f"Breaks {latest}", breaks) +
                       listing(f"Changes since {latest}", commits) + f"Generated from {source}.")
            repository.git("commit", "--quiet", "--allow-empty", "-m", message)
            commit = repository.git("rev-parse", "HEAD", capture=True)
            repository.git("push", "--quiet", "origin", "HEAD:refs/heads/main")
            if not options.skip_releases:
                ensure_assets(record, bundle, commit, token)
            repository.git("tag", "--annotate", version, "-m", f"{message}\nRelease: {options.digest}")
            repository.git("push", "--quiet", "origin", f"refs/tags/{version}")
        print(f"{state} {version} at {commit} from {source}")
        if output := os.environ.get("GITHUB_OUTPUT"):
            with open(output, "a") as handle:
                handle.write(f"version={version}\ncommit={commit}\n")
        publish_docs(record, docs, version, remote, token)
        if not options.skip_releases:
            notes = repository.git("tag", "--list", "--format=%(contents)", version, capture=True)
            ensure_version_release(record, bundle, version, notes, token)
        if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(summary, "a") as handle:
                if state == "published":
                    handle.write(f"Published [Nucleus SDK {version}](https://github.com/{record['repository']}/releases/tag/{version}) "
                                 f"from `{options.revision}`.\n")
                else:
                    handle.write(f"Nucleus SDK `{version}` already exposes the package of `{options.revision}`.\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("bundle", type=Path, help="the archive Collider exported: sdk.release, or with --platform a platform's package")
    parser.add_argument("--revision", required=True, help="the monorepo revision the archive came from")
    parser.add_argument("--digest", required=True, help="the digest the archive must have, as its qualification records it")
    parser.add_argument("--platform", default=None, help="publish this target's package and no version")
    parser.add_argument("--changes", type=Path, default=None, help="what collider ci changes printed of the release, which numbers and describes its version")
    parser.add_argument("--remote", default=None, help="SDK repository URL (defaults to release.json's)")
    parser.add_argument("--skip-releases", action="store_true", help="push git state only (tests)")
    options = parser.parse_args()

    if not re.fullmatch(r"[0-9a-f]{40}", options.revision):
        raise SystemExit("--revision must be a full commit hash")
    if bool(options.platform) == bool(options.changes):
        raise SystemExit("a version is numbered by --changes, and a platform's package has no number")
    if options.skip_releases != bool(options.remote) or (options.remote and not Path(options.remote).is_absolute()):
        raise SystemExit("git-only tests require an absolute local repository")
    token = "" if options.skip_releases else os.environ.get("GH_TOKEN", "")
    if not options.skip_releases and not token:
        raise SystemExit("GH_TOKEN is required")
    if options.platform:
        publish_platform(options, token)
    else:
        publish_version(options, token)


if __name__ == "__main__":
    main()
