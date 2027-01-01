"""Build a SwiftPM executable against the browser slice of Bitmeadow."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parent
ORIGIN = "https://github.com/bitmeadowhq/bitmeadow-sdk"
BUNDLER = {
    "URL": "https://registry.npmjs.org/@esbuild/linux-x64/-/linux-x64-0.25.12.tgz",
    "SHA256": "f7efc127658a108dcda9d4210b01804ee8f5d6b3acbd6d63f20aa51d3b50bd5f",
}


# What an application may import. Each includes the ones before it.
PRODUCTS = ("Bitmeadow", "BitmeadowGPU", "BitmeadowGPUView")
SHADER_PLUGIN = {"plugin": ["BitmeadowShaders", "bitmeadow-sdk"]}


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def package(work, pin):
    version = pin["version"]
    # Evaluate only the root manifest. Resolve the destination product from
    # this distribution before SwiftPM can select native targets on Linux.
    manifest = json.loads(subprocess.check_output([
        "swift", "package", "--scratch-path", work / "scratch", "dump-package",
    ]))
    deps = manifest["dependencies"]
    require(len(deps) == 1 and "sourceControl" in deps[0], "Expected only bitmeadow-sdk")
    dep, = deps[0]["sourceControl"]
    require(dep["identity"] == "bitmeadow-sdk" and
            dep["location"].get("remote") in ([{"urlString": ORIGIN}], [{"urlString": ORIGIN + ".git"}]),
            "Unexpected SDK origin")
    requirement = dep["requirement"]
    lock = Path("Package.resolved")
    pins = [p for p in json.loads(lock.read_text())["pins"] if p["identity"] == "bitmeadow-sdk"]
    require(len(pins) == 1 and pins[0]["location"].removesuffix(".git") == ORIGIN and
            pins[0]["kind"] == "remoteSourceControl" and pins[0]["state"] == pin,
            f"Expected bitmeadow-sdk {version} in {lock}")
    if "range" in requirement:
        bounds, = requirement["range"]
        require(tuple(map(int, bounds["lowerBound"].split("."))) <= tuple(map(int, version.split(".")))
                < tuple(map(int, bounds["upperBound"].split("."))), f"Pin bitmeadow-sdk {version}")
    else:
        require(requirement == {"exact": [version]}, f"Expected exact bitmeadow-sdk {version}")
    targets = [t for t in manifest["targets"] if t["type"] == "executable"]
    require(len(targets) == 1, "Expected a single executable target")
    target = targets[0]
    name = target["name"]
    products = [product for product in PRODUCTS
                if {"product": [product, "bitmeadow-sdk", None, None]} in target["dependencies"]]
    require(re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name) and products and
            len(products) == len(target["dependencies"]),
            "Expected an executable importing only " + ", ".join(PRODUCTS))
    plugins = target.get("pluginUsages") or []
    require(not target.get("path") and target.get("sources") is None and plugins in ([], [SHADER_PLUGIN]),
            "Use the default SwiftPM source layout and no plugin but BitmeadowShaders")
    excluded = [Path("Sources") / name / path for path in target.get("exclude") or []]
    for setting in target["settings"]:
        if setting.get("condition", {}).get("platformNames") == ["macos"]:
            continue
        require(setting["kind"] == {"interoperabilityMode": {"_0": "Cxx"}},
                f"Unsupported browser setting {setting}")
    source = Path("Sources") / name
    files = []
    for path in sorted(source.rglob("*")):
        if any(path.is_relative_to(entry) for entry in excluded):
            continue
        require(not path.is_symlink(), f"Unexpected symlink {path}")
        if path.is_file() and path.suffix == ".swift":
            files.append(path)
        elif path.is_file() and path.suffix.lower() in (".c", ".m", ".mm", ".cpp", ".cc", ".s"):
            raise SystemExit("Only Swift application sources are supported")
    require(files, "Expected Swift sources")
    resources = {}
    for item in target["resources"]:
        path = item["path"]
        require(item["rule"] == {"copy": {}} and re.fullmatch(r"[A-Za-z0-9_-]+\.(txt|sksl|wgsl)", path),
                "Only copied UTF-8 text resources are supported")
        require((source / path).stat().st_size <= 65536, "Text resources are limited to 64 KiB each")
        text = (source / path).read_text(encoding="utf-8")
        if path.endswith(".sksl"):
            require(text.strip() and "\0" not in text, f"Invalid shader resource {path}")
        resources[path] = text
    shaders = []
    if plugins:
        shaders = sorted((source / "Shaders").rglob("*.slang"))
        require(shaders and not any(path.is_symlink() for path in (source / "Shaders").rglob("*")),
                "BitmeadowShaders needs .slang files under Shaders")
    return name, files, resources, shaders, products != ["Bitmeadow"]


def archive(spec, cache, offline):
    cache.mkdir(parents=True, exist_ok=True)
    dest = cache / spec["SHA256"]
    if not dest.exists():
        require(not offline, f"Missing {dest}")
        print("Downloading", spec["URL"], flush=True)
        with tempfile.NamedTemporaryFile(dir=cache, delete_on_close=False) as tmp:
            with urllib.request.urlopen(spec["URL"], timeout=90) as response:
                shutil.copyfileobj(response, tmp)
            tmp.close()
            verify(Path(tmp.name), spec)
            os.replace(tmp.name, dest)
    else:
        verify(dest, spec)
    return dest


def verify(path, spec):
    with path.open("rb") as stream:
        require(hashlib.file_digest(stream, "sha256").hexdigest() == spec["SHA256"],
                f"Wrong SHA-256 for {path}")


def tools(spec, shaders):
    return (("Swift", spec["Swift"]), ("Emscripten", spec["Emscripten"]), ("esbuild", BUNDLER)) + (
        (("Slang", spec["Slang"]),) if shaders else ())


def doctor(work, options):
    spec = json.loads((ROOT / "build.json").read_text())
    *_, shaders, _ = package(work, {"version": options.sdk_version, "revision": options.sdk_revision})
    subprocess.run(["bwrap", "--unshare-all", "--ro-bind", "/usr", "/usr",
                    "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
                    "--", "/usr/bin/true"], check=True)
    for _, pin in tools(spec, shaders):
        archive(pin, options.cache, options.offline)


def build(work, options):
    spec = json.loads((ROOT / "build.json").read_text())
    name, files, resources, shaders, gpu = package(
        work, {"version": options.sdk_version, "revision": options.sdk_revision})
    compiler = Path(spec["Compiler"]).parts[2]
    prefix = compiler + "/usr/"
    for tool, pin in tools(spec, shaders):
        path = archive(pin, options.cache, options.offline)
        if tool == "Slang":
            with zipfile.ZipFile(path) as bundle:
                bundle.extractall(work / "slang")
            (work / "slang/bin/slangc").chmod(0o755)
            continue
        args = ["tar", "-xf", path]
        if tool == "Swift":
            args.append("--exclude=" + prefix + "lib/swift/embedded")
            args.extend(prefix + path for path in (
                "bin/swift-driver", "bin/swiftc", "bin/swift-frontend", "bin/swift-autolink-extract",
                "bin/swift-plugin-server", "bin/clang", "bin/clang-23", "lib/clang", "lib/swift",
            ))
        subprocess.run(args, cwd=work, check=True)

    node = shutil.which("node")
    require(node, "Install Node.js")
    sandbox = [
        "bwrap", "--unshare-all", "--die-with-parent", "--ro-bind", "/usr", "/usr",
        "--symlink", "usr/bin", "/bin", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
        "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--ro-bind", node, "/tools/node",
        "--bind", work, "/work", "--chdir", "/work", "--ro-bind", ROOT / "Shaders", "/shaders",
    ]
    for mount in ("repo", "frameworks", "sdk", "render", "host", "kit", "objects", "port", "skia", "runtime"):
        sandbox.extend(["--ro-bind", ROOT / mount, "/" + mount])
    for file in files:
        sandbox.extend(["--ro-bind", file.resolve(), "/client/" + str(file)])

    if shaders:
        root = Path("Sources") / name / "Shaders"
        sandbox.extend(["--ro-bind", root.resolve(), "/client/Shaders"])

    def run(*args):
        subprocess.run([*sandbox, *args], check=True, env={
            "HOME": "/work", "PATH": "/work/install/bin:/tools:/usr/bin:/bin", "LC_ALL": "C",
            "EMSDK_NODE": "/tools/node", "EM_NODE_JS": "/tools/node", "EM_LLVM_ROOT": "/work/install/bin",
            "EM_BINARYEN_ROOT": "/work/install", "EMCC_CORES": "6",
        })

    out = work / "out"
    out.mkdir()
    run(spec["Compiler"], *spec["Compile"], "-module-name", name,
        *("/client/" + str(file) for file in files), "-o", "Client.o")
    for file in shaders:
        # One annotated entry point each, as the plugin compiles them natively.
        entry = file.stem
        require(entry + ".wgsl" not in resources, f"Two shaders are named {entry}")
        run("/work/slang/bin/slangc", "/client/Shaders/" + str(file.relative_to(root)), "-entry", entry,
            "-target", "wgsl", "-matrix-layout-column-major", "-I", "/shaders", "-o", entry + ".wgsl")
        resources[entry + ".wgsl"] = (work / (entry + ".wgsl")).read_text(encoding="utf-8")
    run(spec["Linker"], *spec["Link"], *(spec["GPU"] if gpu else ()))
    assemble(out, name, resources, run, options.output)


def integrity(path):
    return "sha256-" + base64.b64encode(hashlib.sha256(path.read_bytes()).digest()).decode()


def assemble(out, name, resources, run, output):
    shutil.copytree(ROOT / "runtime", out, dirs_exist_ok=True)
    shutil.copy(ROOT / "kit/runtime.mjs", out)
    shutil.copy(ROOT / "main.js", out)
    bindings = Path("Web/bindings.js")
    if bindings.exists():
        shutil.copy(bindings, out)
    else:
        (out / "bindings.js").write_text("export function bind() {}")
    wasm = out / "app.wasm"
    (out / "assets.json").write_text(json.dumps({"wasm": integrity(wasm), "resources": resources}))
    run("/work/package/bin/esbuild", "out/main.js", "--bundle", "--format=esm",
        "--platform=browser", "--minify", "--outfile=out/site.js")
    script = out / "site.js"
    digest = hashlib.sha256(script.read_bytes())
    for notice in sorted((ROOT / "licenses").iterdir()):
        digest.update(notice.name.encode() + b"\0" + hashlib.sha256(notice.read_bytes()).digest())
    generation = digest.hexdigest()
    with tempfile.TemporaryDirectory(dir=output.parent) as staging:
        site = Path(staging)
        assets = site / generation
        assets.mkdir()
        shutil.copy(script, assets)
        shutil.copy(wasm, assets)
        shutil.copytree(ROOT / "licenses", assets / "licenses")
        page = (ROOT / "index.html").read_text().replace("@title@", name)
        handler = page.split("<script>")[1].split("</script>")[0]
        page = page.replace("@errorHash@", base64.b64encode(hashlib.sha256(handler.encode()).digest()).decode())
        page = page.replace("@assets@", generation).replace("@integrity@", integrity(script))
        (site / "index.html").write_text(page)
        site.chmod(0o755)
        (assets / wasm.name).chmod(0o644)
        site.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    operation = parser.add_mutually_exclusive_group(required=True)
    operation.add_argument("--output", type=Path)
    operation.add_argument("--doctor", action="store_true")
    parser.add_argument("--candidate-archive", type=Path)
    parser.add_argument("--candidate-sha256")
    parser.add_argument("--sdk-version", required=True)
    parser.add_argument("--sdk-revision", required=True)
    parser.add_argument("--cache", type=Path, default=Path.home() / ".cache/bitmeadow-web")
    parser.add_argument("--offline", action="store_true")
    options = parser.parse_args()
    require(sys.version_info >= (3, 12) and sys.platform == "linux" and os.uname().machine == "x86_64",
            "This browser SDK requires Python 3.12+ on Linux x86_64")
    if options.candidate_archive or options.candidate_sha256:
        require(options.candidate_archive and options.candidate_sha256,
                "A candidate requires both its archive and checksum")
        with options.candidate_archive.open("rb") as stream:
            require(hashlib.file_digest(stream, "sha256").hexdigest() == options.candidate_sha256,
                    "Candidate browser archive changed")
    options.cache = options.cache.resolve()
    if options.output:
        require(not options.output.exists(), "Choose a new output directory")
        options.output.parent.mkdir(parents=True, exist_ok=True)
    try:
        with tempfile.TemporaryDirectory() as work:
            if options.doctor:
                doctor(Path(work), options)
            else:
                build(Path(work), options)
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"{error.cmd[0]} exited with status {error.returncode}") from error
    except (OSError, ValueError, KeyError) as error:
        raise SystemExit(f"Browser build failed. {error}") from error
