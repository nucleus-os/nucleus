package main

import (
	"os/exec"
	"runtime"
	"testing"
)

// Exercise the publisher without an installation token or any network access.
func TestCLIDelivery(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("Linux publishes the CLI")
	}
	cmd := exec.CommandContext(t.Context(), "python3", "-I", "-B", "-c", `
import importlib.util, json, tempfile, shutil, hashlib
from pathlib import Path
from unittest.mock import patch
from unittest import TestCase

spec = importlib.util.spec_from_file_location("publisher", "../../../tools/publish-bitmeadow-cli.py")
p = importlib.util.module_from_spec(spec)
spec.loader.exec_module(p)
check = TestCase()
check.assertEqual(p.next_version("v0.0.9"), "v0.0.10")
check.assertEqual(p.next_version(""), "v0.0.1")
for bad in ("0.0.2", "v0.0.01", "v0.1.0", "v0.0.2-rc1"):
    check.assertRaises(SystemExit, p.next_version, bad)
sha = "a" * 40
with patch.object(p, "run", side_effect=["", "cmd/bitmeadow/main.go", sha + " Add @team <tag>"]):
    entries = p.changes("b" * 40, sha, ["cmd/bitmeadow"])
    message = p.notes("v0.0.2", entries, sha, 42)
    check.assertIn("/commit/" + sha, message)
    check.assertIn("/actions/runs/42", message)
    check.assertNotIn("@team", message)
with patch.object(p, "run", side_effect=["", ""]):
    check.assertEqual(p.changes(sha, sha, []), [])
with patch.object(p, "run", return_value=""):
    check.assertEqual(p.baseline(), ("", ""))
first = p.notes("", [], sha, 42)
check.assertIn("The first release.", first)
check.assertNotIn("Changes since", first)
check.assertNotIn("No CLI changes", first)

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    items = []
    for target, name in p.TARGETS.items():
        data = name.encode()
        (root / name).write_bytes(data)
        items.append(dict(target=target, file=name, size=len(data), sha256=hashlib.sha256(data).hexdigest()))
    (root / "manifest.json").write_text(json.dumps(dict(version="v0.0.3", revision=sha, artifacts=items)))
    (root / "provenance.json").write_text("bundle")
    assets = [dict(name=f, digest="sha256:" + hashlib.sha256((root / f).read_bytes()).hexdigest()) for f in p.FILES]
    calls, existing, public = [], [], ["v0.0.2"]
    def gh(*args):
        if args[1] == "api":
            if args[2] == "installation/repositories":
                return p.REPO
            return json.dumps([existing])
        if args[2] == "list":
            return public[0]
        calls.append(args[2])
        if args[2] == "view":
            return json.dumps(dict(isDraft=True, assets=assets))
        if args[2] == "download":
            for name in p.FILES:
                shutil.copy(root / name, args[-1])
    def deliver(approved=True):
        with patch.object(p, "run", gh), patch.object(p, "verify"):
            p.publish(root, "v0.0.2", sha, "main", message, approved)
    deliver(False)
    check.assertEqual(calls, [])
    deliver()
    check.assertEqual(calls, ["create", "upload", "view", "edit", "download"])
    calls.clear()
    # A version published since the plan ends the delivery.
    public[0] = "v0.0.3"
    check.assertRaises(SystemExit, deliver)
    check.assertEqual(calls, [])
    public[0] = "v0.0.2"
    existing.append(dict(tag_name="v0.0.3", draft=False))
    check.assertRaises(SystemExit, deliver)
    check.assertEqual(calls, [])
    existing.clear()
    assets.pop()
    check.assertRaises(SystemExit, deliver)
    check.assertNotIn("edit", calls)
    calls.clear()
    (root / items[0]["file"]).write_bytes(b"wrong")
    check.assertRaises(SystemExit, deliver)
    check.assertEqual(calls, [])
`)
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("CLI delivery: %v\n%s", err, output)
	}
}
