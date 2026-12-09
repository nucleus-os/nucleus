#!/usr/bin/env python3
"""Stage the existing attested Linux Skia prebuilt for the Go SDK proof."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import urllib.request

REGISTRY = "https://ghcr.io/v2/nucleus-os/products"
TOKEN_URL = "https://ghcr.io/token?service=ghcr.io&scope=repository:nucleus-os/products:pull"
TASK = "native-deps.skia.linux-x86_64"


def download(token, kind, descriptor, output):
    digest = descriptor["digest"]
    algorithm, separator, encoded = digest.partition(":")
    if algorithm != "sha256" or separator != ":" or len(encoded) != 64:
        raise ValueError(f"invalid OCI digest: {digest}")
    bytes.fromhex(encoded)
    subprocess.run(
        [
            "curl", "--fail", "--silent", "--show-error", "--location", "--retry", "2",
            "--header", "@-", "--output", os.fspath(output), f"{REGISTRY}/{kind}/{digest}",
        ],
        input=(
            f"Authorization: Bearer {token}\n"
            "Accept: application/vnd.oci.image.manifest.v1+json\n"
        ).encode(),
        check=True,
    )
    with output.open("rb") as file:
        actual = hashlib.file_digest(file, "sha256").hexdigest()
    if actual != encoded or ("size" in descriptor and output.stat().st_size != descriptor["size"]):
        raise ValueError(f"OCI {kind} failed verification: {digest}")


def stage(subject, destination):
    with urllib.request.urlopen(TOKEN_URL, timeout=30) as response:
        token = json.load(response)["token"]
    with tempfile.TemporaryDirectory(dir=destination.parent) as temporary:
        work = Path(temporary)
        manifest_path = work / "manifest.json"
        download(token, "manifests", {"digest": subject}, manifest_path)
        subprocess.run(
            [
                "gh", "attestation", "verify", os.fspath(manifest_path),
                "--repo", "nucleus-os/nucleus",
                "--signer-workflow", "nucleus-os/nucleus/.github/workflows/ci.yml",
                "--source-ref", "refs/heads/main",
            ],
            check=True,
        )
        manifest = json.loads(manifest_path.read_bytes())
        config_path = work / "config.json"
        download(token, "blobs", manifest["config"], config_path)
        config = json.loads(config_path.read_bytes())
        if config["task"] != TASK or len(config["entries"]) != 1 or len(manifest["layers"]) != 1:
            raise ValueError(f"{subject} is not the Linux Skia prebuilt product")
        layer_path = work / "tree.tar"
        download(token, "blobs", manifest["layers"][0], layer_path)
        with tarfile.open(layer_path) as archive:
            archive.extractall(work / "unpacked", filter="data")
        top = config["entries"][0]["archivePath"]
        if not top or Path(top).name != top or top in (".", ".."):
            raise ValueError(f"invalid top-level archive path {top!r}")
        tree = work / "unpacked" / top
        if not (tree / "lib" / "libskia.a").is_file() or not (tree / "include" / "skia").is_dir():
            raise ValueError("Skia product lacks its library and header roots")
        tree.rename(destination)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: fetch-skia-rebuild-input.py SHA256 DESTINATION")
    stage(sys.argv[1], Path(sys.argv[2]))
