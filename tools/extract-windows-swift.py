"""Materialize only the three Swift trees read by the Windows relocation probe."""

import ctypes
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile


# Burn member IDs and cabinet offsets are specific to this pinned release.
# Refuse a new pin until its layout has been checked against the installed role.
PIN = "ead2fd8269437d2fbb993f076f05d04824a93b685f0d290d0cedf4c35a51a525"
CONTAINERS = {
    1312792: (0, 1, 2, 3, 13, 14, 15, 16),
    1527308328: (10, 12, 23, 29, 30, 31, 32),
}
PACKAGES = {0: (13,), 1: (14,), 2: (15,), 3: (16,), 10: (23,), 12: (29, 30, 31, 32)}


def extract(archive, destination, members=()):
    subprocess.run(
        ["7z", "x", "-tCab", "-y", "-bso0", f"-o{destination}", archive, *members],
        check=True,
    )


def cabinets(bundle, scratch):
    """Read the two required attached cabinets without executing Burn."""
    with bundle.open("rb") as source:
        if hashlib.file_digest(source, "sha256").hexdigest() != PIN:
            raise ValueError("Swift download does not match the release pin")
        for offset, members in CONTAINERS.items():
            source.seek(offset)
            magic, size = struct.unpack("<4s4xI", source.read(12))
            if magic != b"MSCF":
                raise ValueError("unexpected Burn layout")
            source.seek(offset)
            cabinet = scratch / "container.cab"
            with cabinet.open("wb") as output:
                while size:
                    block = source.read(min(size, 1024 * 1024))
                    if not block:
                        raise EOFError("truncated cabinet")
                    output.write(block)
                    size -= len(block)
            extract(cabinet, scratch, [f"a{i}" for i in members])
            cabinet.unlink()


def tables(package):
    """Open MSI tables read-only. Never run an MSI action or register a product."""
    msi = ctypes.WinDLL("msi.dll")

    def check(status):
        if status:
            raise ctypes.WinError(status)

    database = ctypes.c_uint()
    check(msi.MsiOpenDatabaseW(str(package), None, ctypes.byref(database)))

    def rows(table, *columns):
        view = ctypes.c_uint()
        query = "SELECT " + ", ".join(f"`{c}`" for c in columns) + f" FROM `{table}`"
        check(msi.MsiDatabaseOpenViewW(database, query, ctypes.byref(view)))
        try:
            check(msi.MsiViewExecute(view, 0))
            while True:
                record = ctypes.c_uint()
                status = msi.MsiViewFetch(view, ctypes.byref(record))
                if status == 259:  # ERROR_NO_MORE_ITEMS
                    return
                check(status)
                try:
                    row = []
                    for index in range(1, len(columns) + 1):
                        text = ctypes.create_unicode_buffer(1024)
                        size = ctypes.c_uint(len(text))
                        check(msi.MsiRecordGetStringW(record, index, text, ctypes.byref(size)))
                        row.append(text.value)
                    yield row
                finally:
                    msi.MsiCloseHandle(record)
        finally:
            msi.MsiCloseHandle(view)

    try:
        return (
            {
                key: (parent, name)
                for key, parent, name in rows("Directory", "Directory", "Directory_Parent", "DefaultDir")
            },
            dict(rows("Component", "Component", "Directory_")),
            list(rows("File", "File", "Component_", "FileName")),
        )
    finally:
        msi.MsiCloseHandle(database)


def materialize(scratch, root):
    # The runtime MSI sets these two directory properties at install time.
    runtime = root / "Runtimes/6.4.4/usr"
    fixed = {
        "INSTALLROOT": root,
        "RUNTIMEDIR_amd64": runtime / "bin",
        "LIBEXECDIR_amd64": runtime / "libexec/swift",
    }
    for number, payloads in PACKAGES.items():
        directories, components, files = tables(scratch / f"a{number}")
        contents = scratch / f"files{number}"
        for payload in payloads:
            extract(scratch / f"a{payload}", contents)

        def directory(key):
            if key in fixed:
                return fixed[key]
            parent, name = directories[key]
            return directory(parent) / name.split("|")[-1]

        for key, component, name in files:
            target = directory(components[component]) / name.split("|")[-1]
            relative = target.resolve().relative_to(root)
            if relative.parts[0] not in {"Platforms", "Toolchains", "Runtimes"}:
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            # A same-volume move preserves the private scratch ACL. Create
            # a fresh file so Collider's per-tree AppContainer read grant
            # can propagate through the destination directories.
            shutil.copyfile(contents / key, target)


def main(bundle, root):
    inputs = Path(__file__).resolve().parents[1] / "collider/toolchain/toolchain-inputs.json"
    if json.loads(inputs.read_text())["windowsToolchain"]["sha256"] != PIN:
        raise ValueError("review the new Windows installer layout before running this probe")
    root.mkdir(parents=True)
    with tempfile.TemporaryDirectory(dir=root.parent) as scratch:
        cabinets(bundle, Path(scratch))
        materialize(Path(scratch), root)
    print(f"Extracted Swift under {root}")


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]).resolve())
