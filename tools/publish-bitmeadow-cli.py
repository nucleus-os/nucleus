"""Plan and publish a signed Bitmeadow CLI release from protected main."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

REPO = "bitmeadowhq/cli"
SOURCE = "bitmeadowhq/bitmeadow"
URL = f"https://github.com/{SOURCE}"
TARGETS = {
    "linux/amd64": "bitmeadow-linux-amd64",
    "darwin/arm64": "bitmeadow-darwin-arm64",
    "windows/amd64": "bitmeadow-windows-amd64.exe",
}
FILES = {"manifest.json", "provenance.json", *TARGETS.values()}


def run(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def next_version(tag):
    """The version after `tag`, or the first one when nothing is published."""
    if not tag:
        return "v0.0.1"
    match = re.fullmatch(r"v0\.0\.(0|[1-9][0-9]*)", tag)
    require(match, f"Expected a stable v0.0.x baseline, got {tag}")
    return f"v0.0.{int(match[1]) + 1}"


def latest():
    """The public version users install, or nothing before the first release."""
    return run("gh", "release", "list", "--repo", REPO, "--exclude-drafts", "--exclude-pre-releases",
               "--json", "tagName,isLatest", "--jq", '[.[] | select(.isLatest)][0].tagName // ""')


def verify(path, revision):
    require(re.fullmatch("[0-9a-f]{40}", revision), "Invalid CLI source revision")
    run("gh", "attestation", "verify", path, "--bundle", path.parent / "provenance.json",
        "--repo", SOURCE, "--signer-workflow", SOURCE + "/.github/workflows/cli-candidate.yml",
        "--source-ref", "refs/heads/main", "--source-digest", revision, "--deny-self-hosted-runners")


def baseline():
    tag = latest()
    if not tag:
        return "", ""
    next_version(tag)
    with tempfile.TemporaryDirectory() as tmp:
        # The build job has no write credential for the distribution repository.
        for name in ("manifest.json", "provenance.json"):
            run("curl", "-fsSL", "--proto", "=https", "--retry", "3", "--output", Path(tmp) / name,
                f"https://github.com/{REPO}/releases/download/{tag}/{name}")
        path = Path(tmp) / "manifest.json"
        manifest = json.loads(path.read_bytes())
        require(manifest["version"] == tag, "Public tag and manifest disagree")
        verify(path, manifest["revision"])
        return tag, manifest["revision"]


def inputs():
    # Include platform-specific dependencies even when planning from Linux.
    paths = {"collider/go.mod", "collider/go.sum", "collider/cmd/bitmeadowpackage/*.go"}
    prefix = "github.com/bitmeadowhq/bitmeadow/collider/"
    for target in TARGETS:
        system, arch = target.split("/")
        env = dict(os.environ, GOOS=system, GOARCH=arch, CGO_ENABLED="0")
        packages = run(os.environ.get("COLLIDER", "tools/collider"), "--go-tool",
                       "list", "-deps", "./cmd/bitmeadow", env=env)
        for package in packages.splitlines():
            if package.startswith(prefix):
                paths.add(":(glob)collider/" + package[len(prefix):] + "/*")
    return [*sorted(paths), ":(exclude)**/*_test.go", ":(exclude)**/*.md"]


def changes(base, revision, paths):
    run("git", "merge-base", "--is-ancestor", base, revision)
    if not run("git", "diff", "--name-only", base, revision, "--", *paths):
        return []
    log = run("git", "log", "--format=%H %s", base + ".." + revision, "--", *paths)
    return [line.split(" ", 1) for line in log.split("\n")]


def notes(tag, commits, revision, run_id):
    lines = [f"## Changes since {tag}", ""] if tag else ["The first release."]
    for sha, subject in commits:
        # Keep commit titles literal and suppress mentions in release Markdown.
        title = subject.replace("`", "ʼ").replace("@", "@\u200b")
        lines.append(f"- [{sha[:9]}]({URL}/commit/{sha}) `{title}`")
    if tag and not commits:
        lines.append("No CLI changes. Delivery will keep the current release.")
    lines += ["", f"[Install Bitmeadow](https://github.com/{REPO}#installation) or run `bitmeadow update`.",
              "", f"[Source revision]({URL}/commit/{revision}) · [Signed build]({URL}/actions/runs/{run_id})"]
    return "\n".join(lines) + "\n"


def plan():
    tag, base = baseline()
    revision = os.environ["GITHUB_SHA"]
    commits = changes(base, revision, inputs()) if tag else []
    text = notes(tag, commits, revision, os.environ["GITHUB_RUN_ID"])
    Path(os.environ["RUNNER_TEMP"], "notes.md").write_text(text)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(f"# CLI {next_version(tag)} preview\n\n{text}", file=summary)
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"previous={tag}\nbase={base}\nversion={next_version(tag)}", file=output)
        print("changed=" + str(not tag or bool(commits)).lower(), file=output)


def validate(directory, version, revision):
    require({p.name for p in directory.iterdir()} == FILES, "Unexpected candidate contents")
    manifest = json.loads((directory / "manifest.json").read_bytes())
    require(manifest["version"] == version and manifest["revision"] == revision, "Wrong CLI build")
    artifacts = manifest["artifacts"]
    require(len(artifacts) == len(TARGETS) and
            {a["target"]: a["file"] for a in artifacts} == TARGETS, "Wrong CLI targets")
    for item in artifacts:
        data = (directory / item["file"]).read_bytes()
        require(len(data) == item["size"] and hashlib.sha256(data).hexdigest() == item["sha256"],
                "Corrupt executable " + item["file"])
    for name in sorted(FILES - {"provenance.json"}):
        verify(directory / name, revision)


def publish(directory, previous, revision, installer, text, approved):
    version = next_version(previous)
    validate(directory, version, revision)
    require(latest() == previous, "Public version advanced. Start a new delivery.")
    require(run("gh", "api", "installation/repositories", "--jq",
                ".repositories[].full_name") == REPO, "Expected a CLI-only installation token")
    if not approved:
        return
    # A partial upload must remain private. Only resume our own unpublished draft.
    releases = json.loads(run("gh", "api", "--paginate", "--slurp", f"repos/{REPO}/releases"))
    matches = [r for page in releases for r in page if r["tag_name"] == version]
    title = f"Bitmeadow CLI {version}"
    if matches:
        draft, = matches
        require(draft["draft"] and draft["name"] == title and draft["target_commitish"] == installer,
                "Refusing to replace an existing release")
        run("gh", "release", "edit", version, "--repo", REPO, "--notes", text)
    else:
        run("gh", "release", "create", version, "--repo", REPO, "--draft", "--target", installer,
            "--title", title, "--notes", text)
    run("gh", "release", "upload", version, "--repo", REPO, "--clobber",
        *(directory / name for name in sorted(FILES)))
    draft = json.loads(run("gh", "release", "view", version, "--repo", REPO, "--json", "assets,isDraft"))
    expected = {name: "sha256:" + hashlib.sha256((directory / name).read_bytes()).hexdigest()
                for name in FILES}
    require(draft["isDraft"] and {a["name"]: a["digest"] for a in draft["assets"]} == expected,
            "Incomplete or corrupted draft")
    run("gh", "release", "edit", version, "--repo", REPO, "--draft=false", "--latest")
    with tempfile.TemporaryDirectory() as tmp:
        run("gh", "release", "download", version, "--repo", REPO, "--dir", tmp)
        for name in FILES:
            require((Path(tmp) / name).read_bytes() == (directory / name).read_bytes(),
                    "Public asset differs from candidate: " + name)


if __name__ == "__main__":
    if sys.argv[1:] == ["plan"]:
        plan()
    elif sys.argv[1:] == ["publish"]:
        publish(Path("candidate"), os.environ["PREVIOUS"], os.environ["GITHUB_SHA"],
                os.environ["INSTALLER"], Path("notes/notes.md").read_text(),
                os.environ["APPROVED"] == "true")
    else:
        raise SystemExit("Expected plan or publish")
