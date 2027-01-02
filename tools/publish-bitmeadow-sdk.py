#!/usr/bin/env python3
"""Publish one protected-main SDK release archive to bitmeadowhq/bitmeadow-sdk.

The archive comes from the selected Collider SDK task and must be the
bytes `--digest sha256:HEX` names, which is the digest the release's
qualification records:

    package/                              the generated SwiftPM package tree
    *.xcframework.zip                     public and private macOS frameworks
                                          and the Linux archive
    BitmeadowSlang.artifactbundle.zip       the Linux shader compiler
    BitmeadowAndroid-arm64-v8a.zip          Android, which the Bitmeadow CLI installs
    BitmeadowWeb-wasm32.tar.gz              Web, which the Bitmeadow CLI installs
    docs.tar.gz                           the DocC site, its base path's version a placeholder
    release.json                          repository, version placeholder, and each asset
                                          with its checksum, its platform and, for one the
                                          CLI installs, its descriptor in the package

A version is one commit, one tag and one GitHub release, which carries every
platform's assets. SwiftPM and the Bitmeadow CLI fetch them from that release, so the
archive names them under the version placeholder and publication fills the
version in. Publication is idempotent and ordered so that nothing is public
until everything is in place:

1. A tree identical to the latest version's, once that version is filled in,
   publishes no version: the latest is the release's.
2. Otherwise the version is numbered from `--changes`, which names what
   `collider ci changes` found the release to change of the newest version:
   always `0.0.P+1` until 0.1, then `0.N+1.0` when it breaks anything and
   `0.N.P+1` when it does not. A comparison made with any other version
   publishes nothing.
3. A draft release takes the notes and every asset. No consumer sees a draft,
   and one that an interrupted publication left is replaced.
4. The commit on `main` and the annotated version tag are pushed as one
   atomic update. The tag's message lists the breaks and the commits, and
   names the source revision and the release digest.
5. The draft is published, and each asset is downloaded through its public
   URL and its checksum compared. The URL of a release published a moment
   ago may not answer yet, so a missing asset is asked for again for up to a
   minute.
6. The version's documentation joins the `gh-pages` branch, which GitHub
   Pages serves: the newest DOCS_KEPT versions' sites, a root page
   redirecting to the newest, and `.nojekyll`, as one commit with no
   history so the repository does not grow with every publication.

A tree identical to the latest version's goes through the last two steps
again, so a publication that stopped after its tag is completed by the next
run: a tag exists only once its draft was whole.

With `--preview NAME` the archive is what a pull request joined, and it
becomes a preview of the next version: `0.0.P+1-NAME.K`, or `0.N+1.0-NAME.K`
from 0.1 on. A preview is a tag and a GitHub pre-release and touches nothing
else: not `main`, not the latest release, not the documentation. SwiftPM
gives one only to an application that names it, and no numbered version
counts or follows it. A tree the newest preview of that name already exposes
publishes none.

Either way the step's outputs name the version that exposes the release and
the commit it resolves to, so what follows can exercise and record it.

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
import zipfile
from pathlib import Path

VERSION_TAG = re.compile(r"^0\.(\d+)\.(\d+)$")
PREVIEW_NAME = re.compile(r"^[a-z][0-9a-z]*(-[0-9a-z]+)*$")
ARCHIVE_DIGEST =re.compile(r"^sha256:([0-9a-f]{64})$")
DOCS_BRANCH = "gh-pages"
DOCS_KEPT = 5
ASSET_WAIT = 60
# GitHub refuses release notes of more than 125,000 characters.
LISTED = 400
# A file at the package's root that binds a platform's download to its commit.
DESCRIPTOR = re.compile(r"^Bitmeadow([A-Za-z]+)\.json$")
COMMITTER = {
    "GIT_AUTHOR_NAME": "Bitmeadow SDK",
    "GIT_AUTHOR_EMAIL": "sdk@bitmeadow.cloud",
    "GIT_COMMITTER_NAME": "Bitmeadow SDK",
    "GIT_COMMITTER_EMAIL": "sdk@bitmeadow.cloud",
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
    """Numbers the version after `latest`: from 0.1 on, a new minor when it breaks anything."""
    if latest is None:
        return "0.0.1"
    minor, patch = version_key(latest)
    return f"0.{minor + 1}.0" if breaks and minor else f"0.{minor}.{patch + 1}"


def previews(latest, name, tags):
    """Returns the previews of the version after `latest` called `name`, oldest first, and the next one's version.

    A preview promises nothing about the API, so it precedes the version that
    may break it.
    """
    series = f"{next_version(latest, breaks=True)}-{name}."
    numbers = sorted(int(tag.removeprefix(series)) for tag in tags if re.fullmatch(re.escape(series) + r"[1-9]\d*", tag))
    return [f"{series}{number}" for number in numbers], f"{series}{numbers[-1] + 1 if numbers else 1}"


def requirement(version):
    """The SwiftPM requirement that takes no version that may break `version`'s API."""
    minor, _ = version_key(version)
    return f'.upToNextMinor(from: "{version}")' if minor > 0 else f'exact: "{version}"'


def load_changes(path, latest):
    """Reads the breaks and commits, which must be told from `latest`."""
    comparison = json.loads(path.read_text())
    follows = comparison["follows"]
    if follows != (latest or ""):
        raise SystemExit(f"the release was compared with {follows or 'no version'}, and the newest is {latest or 'none'}")
    breaks = comparison["breaks"]
    commits = [f"{commit['title']} (bitmeadowhq/bitmeadow@{commit['revision'][:12]})" for commit in comparison["commits"]]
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
    downloads = "SwiftPM downloads desktop binaries from this release.\n"
    platforms = {asset["platform"] for asset in record["assets"]}
    if "Android" in platforms:
        downloads += ("For Android on Linux, resolve the package and run "
                      "`bitmeadow doctor --platform android --yes` from the application directory.\n")
    if "Web" in platforms:
        downloads += "For Web on Linux, resolve the package and run `bitmeadow build --platform web --output site`.\n"
    return (f"```swift\n.package(url: \"{url}\", {requirement(version)})\n```\n\n{body}\n\n"
            f"{downloads}")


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

    def replace_tree(self, package, placeholder, version):
        """Stages the package as `version` carries it."""
        for entry in self.path.iterdir():
            if entry.name == ".git":
                continue
            shutil.rmtree(entry) if entry.is_dir() and not entry.is_symlink() else entry.unlink()
        shutil.copytree(package, self.path, dirs_exist_ok=True, symlinks=True)
        manifest = self.path / "Package.swift"
        manifest.write_text(manifest.read_text(encoding="utf-8").replace(placeholder, version), encoding="utf-8")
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

    The address answers 404 for a moment after its release is published, so a
    missing asset is asked for again until ASSET_WAIT seconds have passed.
    Any other answer fails at once.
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


def view_release(record, version, token):
    """Returns whether the version's release is a draft, or None without one."""
    result = gh("release", "view", version, "--repo", record["repository"], "--json", "isDraft", token=token, capture=True, check=False)
    return None if result.returncode else json.loads(result.stdout)["isDraft"]


def draft_release(record, bundle, version, message, token):
    """Drafts a version's release, whole, before the version's tag exists.

    A release already under the number is the draft of a publication that
    stopped before its tag, perhaps of another tree, so it is replaced.
    Deliveries take turns: no other publisher is at work on it.
    """
    repository = record["repository"]
    existing = view_release(record, version, token)
    if existing is False:
        raise SystemExit(f"{repository} has a release {version} and no tag for it")
    if existing:
        gh("release", "delete", version, "--yes", "--repo", repository, token=token)
    kind = [] if VERSION_TAG.match(version) else ["--prerelease"]
    gh("release", "create", version, *(str(bundle / asset["name"]) for asset in record["assets"]), "--repo", repository,
       "--draft", *kind, "--title", f"Bitmeadow SDK {version}", "--notes", release_notes(record, version, message), token=token)


def publish_release(record, version, token):
    """Publishes a tagged version's draft, unless an earlier publication did."""
    draft = view_release(record, version, token)
    if draft is None:
        raise SystemExit(f"{record['repository']} has the tag {version} and no release for it")
    if draft:
        latest = "--latest" if VERSION_TAG.match(version) else "--latest=false"
        gh("release", "edit", version, "--draft=false", latest, "--verify-tag", "--repo", record["repository"], token=token)


def verify_assets(record, version):
    """Requires each asset's public address to serve the bytes the manifest names."""
    for asset in record["assets"]:
        url = download_url(record, version, asset)
        if served(url) != asset["checksum"]:
            raise SystemExit(f"{url} does not match checksum {asset['checksum']}")
        print(f"verified {asset['name']}")


def download_url(record, version, asset):
    """The address SwiftPM downloads a version's asset from."""
    return f"https://github.com/{record['repository']}/releases/download/{version}/{asset['name']}"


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
    <title>Bitmeadow SDK documentation</title>
    <meta http-equiv="refresh" content="0; url={newest}/documentation/">
    <link rel="canonical" href="/{repository_name}/{newest}/documentation/">
  </head>
  <body>
    <p>Bitmeadow SDK documentation. The newest version is
      <a href="{newest}/documentation/">{newest}</a>.</p>
    <ul>
{links}
    </ul>
  </body>
</html>
"""


def publish_docs(record, docs, version, remote, token):
    """Adds `version`'s site to the Pages branch, keeping the newest versions."""
    placeholder = record["versionPlaceholder"]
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
            "commit-tree", tree, "-m", f"Bitmeadow SDK documentation {', '.join(kept)}", capture=True,
        )
        pages.git("push", "--quiet", f"--force-with-lease=refs/heads/{DOCS_BRANCH}:{heads.split()[0] if heads else ''}", "origin", f"{commit}:refs/heads/{DOCS_BRANCH}")
        print(f"published documentation for {', '.join(kept)}")


def check_descriptors(bundle, record):
    """Requires each descriptor in the package to have one download, and each such download its descriptor."""
    described = [asset["descriptor"] for asset in record["assets"] if asset.get("descriptor")]
    held = [entry.name for entry in (bundle / "package").iterdir() if DESCRIPTOR.match(entry.name)]
    for descriptor in sorted({*described, *held}):
        if described.count(descriptor) != 1 or descriptor not in held or descriptor not in record["packageEntries"]:
            raise SystemExit(f"{descriptor}: a platform the CLI installs needs one descriptor and one archive")
    for asset in record["assets"]:
        if asset.get("descriptor"):
            check_descriptor(bundle, asset)


def check_descriptor(bundle, asset):
    """Binds a CLI download to its SDK commit outside SwiftPM's binary targets."""
    name, platform = asset["name"], asset["platform"]
    path = bundle / "package" / asset["descriptor"]
    if asset["descriptor"] != f"Bitmeadow{platform}.json" or not path.is_file():
        raise SystemExit(f"{asset['descriptor']} does not describe the {platform} SDK")
    expected = {"asset": name, "sha256": asset["checksum"]}
    if platform == "Android":
        with zipfile.ZipFile(bundle / name) as archive:
            manifest = f"{name.removesuffix('.zip')}/android-sdk.json"
            if archive.namelist().count(manifest) != 1:
                raise SystemExit("the Android SDK needs one inner manifest")
            with archive.open(manifest) as stream:
                expected["manifestSHA256"] = sha256(stream)
    if json.loads(path.read_text(encoding="utf-8")) != expected:
        raise SystemExit(f"{platform} descriptor does not match the release archive")


def load_record(bundle):
    """Reads an unpacked bundle's record and checks the bundle against it."""
    record = json.loads((bundle / "release.json").read_text())
    if record["repository"] != "bitmeadowhq/bitmeadow-sdk":
        raise SystemExit("unexpected SDK repository")
    package = bundle / "package"
    # Artifact transport has dropped hidden files before; the assembler
    # recorded what the package root holds, so a lost entry stops publication.
    missing = [name for name in record["packageEntries"] if not (package / name).exists()]
    if missing:
        raise SystemExit(f"the release bundle lost {', '.join(missing)} on the way here")
    placeholder = record["versionPlaceholder"]
    manifest = (package / "Package.swift").read_text(encoding="utf-8")
    if not all(re.fullmatch(r"[A-Za-z]+", asset.get("platform", "")) for asset in record["assets"]):
        raise SystemExit("release.json does not name each asset's platform")
    swift = [asset for asset in record["assets"] if not asset.get("descriptor")]
    if not swift or not placeholder or manifest.count(placeholder) != len(swift):
        raise SystemExit("the manifest does not download each asset from the version's release")
    for asset in swift:
        if not re.fullmatch(r"[A-Za-z0-9_]+\.(xcframework|artifactbundle)\.zip", asset["name"]):
            raise SystemExit("unexpected release asset name")
        if download_url(record, placeholder, asset) not in manifest:
            raise SystemExit(f"the manifest does not download {asset['name']} from the version's release")
    for asset in record["assets"]:
        if not re.fullmatch(r"[A-Za-z0-9_-]+(\.[a-z]+)?\.(zip|tar\.gz)", asset["name"]):
            raise SystemExit("unexpected release asset name")
        path = bundle / asset["name"]
        with path.open("rb") as file:
            if sha256(file) != asset["checksum"]:
                raise SystemExit(f"{path} does not match release.json")
    check_descriptors(bundle, record)
    return record


def platforms_of(repository, version):
    """Returns the platforms a version carries, as its files name them: a type's name spells macOS MacOS."""
    entries = repository.git("ls-tree", "--name-only", version, capture=True).splitlines()
    manifest = repository.git("show", f"{version}:Package.swift", capture=True)
    # A platform's binary is an XCFramework. The manifest downloads the
    # shader compiler too, which is an artifact bundle.
    return ({match.group(1) for match in map(DESCRIPTOR.match, entries) if match} |
            set(re.findall(rf"/releases/download/{re.escape(version)}/Bitmeadow([A-Za-z]+)\.xcframework\.zip", manifest)))


def describe_platforms(record, latest, held):
    """Lists what the release carries, adds to `latest` and leaves out, whose platforms are `held`.

    Refuses to drop a platform `latest` has, unless the record says it is
    left out and why.
    """
    carried = list(dict.fromkeys(asset["platform"] for asset in record["assets"]))
    omissions = record.get("without", [])
    told = {name.lower() for name in carried + [omission["platform"] for omission in omissions]}
    if dropped := sorted(platform for platform in held if platform.lower() not in told):
        raise SystemExit(f"this release drops {', '.join(dropped)}, which the latest SDK includes, and does not say why")
    lines = [", ".join(carried)]
    had = {platform.lower() for platform in held}
    if added := [platform for platform in carried if latest and platform.lower() not in had]:
        lines.append(f"New since {latest}: {', '.join(added)}")
    for omission in omissions:
        newest = f"The newest version that includes it is {omission['newest']}" if omission.get("newest") else "No version includes it yet"
        lines.append(f"Without {omission['platform']}: {omission['reason']}. {newest}")
    return lines


def require_digest(options):
    """Requires the archive to be the bytes `--digest` names."""
    named = ARCHIVE_DIGEST.fullmatch(options.digest or "")
    if not named:
        raise SystemExit("--digest must be sha256: and 64 hexadecimal digits")
    if not options.bundle.is_file():
        raise SystemExit("a release is published from the archive Collider exported")
    with options.bundle.open("rb") as file:
        if sha256(file) != named.group(1):
            raise SystemExit(f"{options.bundle} is not the archive {options.digest}")


def publish_version(options, token):
    """Publishes the release as the next version."""
    require_digest(options)
    source = f"bitmeadowhq/bitmeadow@{options.revision}"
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
        package, placeholder = bundle / "package", record["versionPlaceholder"]
        latest = latest_version(tags)
        platforms = describe_platforms(record, latest, platforms_of(repository, latest) if latest else set())
        exposed = latest
        if options.preview:
            earlier, preview = previews(latest, options.preview, tags)
            exposed = earlier[-1] if earlier else None
        if exposed:
            repository.replace_tree(package, placeholder, exposed)
        if exposed and repository.tree_equals(exposed):
            # The latest version already exposes this tree: an earlier
            # publication of the same package, complete or interrupted
            # after its tag. It is this release's version.
            version, state = exposed, "unchanged since"
        else:
            if options.preview:
                version, state = preview, "published"
                message = (f"Bitmeadow SDK {version}\n\nA preview of unmerged work in bitmeadowhq/bitmeadow#{options.pull_request}. "
                           "It can change or be dropped, and no version follows it.\n\n" + listing("Platforms", platforms) +
                           f"Generated from {source}, merged with main.")
                published = [f"refs/tags/{version}"]
            else:
                breaks, commits = load_changes(options.changes, latest)
                version, state = next_version(latest, breaks), "published"
                message = (f"Bitmeadow SDK {version}\n\n" + listing("Platforms", platforms) + listing(f"Breaks {latest}", breaks) +
                           listing(f"Changes since {latest}", commits) + f"Generated from {source}.")
                published = ["HEAD:refs/heads/main", f"refs/tags/{version}"]
            repository.replace_tree(package, placeholder, version)
            named = f"{message}\nRelease: {options.digest}"
            if not options.skip_releases:
                draft_release(record, bundle, version, named, token)
            repository.git("commit", "--quiet", "-m", message)
            repository.git("tag", "--annotate", version, "-m", named)
            repository.git("push", "--quiet", "--atomic", "origin", *published)
        commit = repository.git("rev-parse", f"{version}^{{commit}}", capture=True)
        print(f"{state} {version} at {commit} from {source}")
        if not options.skip_releases:
            publish_release(record, version, token)
            verify_assets(record, version)
        if output := os.environ.get("GITHUB_OUTPUT"):
            with open(output, "a") as handle:
                handle.write(f"version={version}\ncommit={commit}\n")
        if not options.preview:
            publish_docs(record, docs, version, remote, token)
        if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(summary, "a") as handle:
                if state == "published":
                    handle.write(f"Published [Bitmeadow SDK {version}](https://github.com/{record['repository']}/releases/tag/{version}) "
                                 f"from `{options.revision}`.\n")
                else:
                    handle.write(f"Bitmeadow SDK `{version}` already exposes the package of `{options.revision}`.\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("bundle", type=Path, help="the sdk.release archive Collider exported")
    parser.add_argument("--revision", required=True, help="the monorepo revision the archive came from")
    parser.add_argument("--digest", required=True, help="the digest the archive must have, as collider ci assemble printed it")
    kind = parser.add_mutually_exclusive_group(required=True)
    kind.add_argument("--changes", type=Path, help="what collider ci changes printed of the release, which numbers and describes its version")
    kind.add_argument("--preview", metavar="NAME", help="publish what a pull request joined as a preview of this name")
    parser.add_argument("--pull-request", type=int, help="the pull request a preview came from")
    parser.add_argument("--remote", default=None, help="SDK repository URL (defaults to release.json's)")
    parser.add_argument("--skip-releases", action="store_true", help="push git state only (tests)")
    options = parser.parse_args()

    if not re.fullmatch(r"[0-9a-f]{40}", options.revision):
        raise SystemExit("--revision must be a full commit hash")
    if options.preview is not None and (len(options.preview) > 40 or not PREVIEW_NAME.fullmatch(options.preview)):
        raise SystemExit("a preview's name is lowercase letters, digits and single hyphens, starts with a letter and has at most 40 characters")
    if (options.preview is None) != (options.pull_request is None):
        raise SystemExit("--preview and --pull-request go together")
    if options.skip_releases != bool(options.remote) or (options.remote and not Path(options.remote).is_absolute()):
        raise SystemExit("git-only tests require an absolute local repository")
    token = "" if options.skip_releases else os.environ.get("GH_TOKEN", "")
    if not options.skip_releases and not token:
        raise SystemExit("GH_TOKEN is required")
    publish_version(options, token)


if __name__ == "__main__":
    main()
