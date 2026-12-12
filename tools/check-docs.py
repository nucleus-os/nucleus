"""Check the documentation inventory and local links against a checkout or Git tree."""

import posixpath
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote, urlsplit


def git(*args):
    return subprocess.check_output(["git", *args]).decode()


revision = sys.argv[1] if len(sys.argv) > 1 else None
if revision:
    files = set(git("ls-tree", "-r", "--name-only", "-z", revision).split("\0"))
else:
    files = set(git("ls-files", "-z", "--cached", "--others", "--exclude-standard").split("\0"))
    files = {p for p in files if Path(p).exists()}
files.discard("")
paths = files | {str(parent) for p in files for parent in Path(p).parents}
index = "docs/README.md"
docs = {p for p in files if p.startswith("docs/") and p.endswith(".md")}
pages = docs | {p for p in files if p == "AGENTS.md" or Path(p).name == "README.md"}
errors = []
names = {}
inventory = set()
anchors = {}
links = []

for path in sorted(pages):
    text = git("show", f"{revision}:{path}") if revision else Path(path).read_text()
    if path in docs and path != index:
        name = Path(path).name
        if not re.fullmatch(r"(?:[a-z0-9]+(?:-[a-z0-9]+)*/){1,2}[a-z0-9]+(?:-[a-z0-9]+)*\.md", path[5:]):
            errors.append(f"{path}: use a domain, optional subdomain and kebab-case filename")
        if name in names:
            errors.append(f"{path}: duplicate of {names[name]}")
        names[name] = path
        if name.endswith("-plan.md") or text.split("\n", 1)[0].lower().endswith(" plan"):
            # Phase-level statuses later in the document have their own semantics.
            header = text.partition("\n")[2].lstrip()
            if not re.match(r"Status: (?:(?:active|deferred|complete)(?=[.\s]|$)|superseded by \[[^]]+\]\([^)]+\.md\))", header):
                errors.append(f"{path}: missing or invalid opening plan status")

    headings = anchors[path] = set()
    fence = None
    for number, line in enumerate(text.splitlines(), 1):
        marker = line.lstrip()[:3]
        if marker in ("~~~", "```"):
            if not fence:
                fence = marker
            elif marker == fence:
                fence = None
            continue
        if fence:
            continue
        if heading := re.match(r"^#{1,6}\s+(.+)", line):
            title = re.sub(r"\[([^]]+)\]\([^)]+\)", r"\1", heading[1])
            base = re.sub(r"[^\w -]", "", title.strip().lower()).replace(" ", "-")
            slug = base
            count = 0
            while slug in headings:
                count += 1
                slug = f"{base}-{count}"
            headings.add(slug)
        for url in re.findall(r"\]\(([^()\s]+)\)", line):
            parts = urlsplit(url)
            if parts.scheme or parts.netloc:
                continue
            dest = unquote(parts.path)
            target = posixpath.normpath(posixpath.join(posixpath.dirname(path), dest)) if dest else path
            if path == index:
                inventory.add(target)
            links.append((path, number, target, unquote(parts.fragment)))

for path, number, target, slug in links:
    if target not in paths:
        errors.append(f"{path}:{number}: missing {target}")
    elif slug and target in anchors and slug not in anchors[target]:
        errors.append(f"{path}:{number}: missing {target}#{slug}")
for path in sorted(docs - inventory - {index}):
    errors.append(f"{path}: add a link from {index}")
if index not in docs:
    errors.append(f"missing {index}")
if errors:
    sys.exit("\n".join(errors))
print(f"docs: {len(docs)} documents, {len(links)} local links checked")
