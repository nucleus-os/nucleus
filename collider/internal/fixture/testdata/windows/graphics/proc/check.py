"""Run the pinned Skia tool selection and archive combiner on Dawn's proc layer."""
import argparse
from pathlib import Path
import shlex
import subprocess
import sys

inputs = Path(sys.argv[1])
helpers = inputs / "third_party/dawn"
sys.path.insert(0, str(helpers))
import cmake_utils as skia

cmd = subprocess.check_output(["ninja", "-t", "commands", "dawn_combined.lib"], text=True)
command = shlex.split(cmd)
if Path(command[1]).resolve() != helpers / "build_dawn.py":
    raise RuntimeError("Unexpected Dawn action")
parser = argparse.ArgumentParser()
skia.add_common_cmake_args(parser)
args, extra = parser.parse_known_args(command[2:])
if "--dawn_enable_d3d12=true" not in extra:
    raise RuntimeError("Expected a D3D12 configuration")
system, cpu = skia.get_cmake_os_cpu(args.target_os, args.target_cpu)
config, flags, link = skia.get_windows_settings(args)
build = "proc-build"
subprocess.run([
    "cmake", "-S", str(Path(__file__).parent), "-B", build, "-G", "Ninja",
    "-DCMAKE_BUILD_TYPE=Release", f"-DCMAKE_SYSTEM_NAME={system}",
    f"-DCMAKE_SYSTEM_PROCESSOR={cpu}", f"-DCMAKE_C_COMPILER={args.cc}",
    f"-DCMAKE_CXX_COMPILER={args.cxx}", *config,
    "-DCMAKE_CXX_FLAGS=" + " ".join(flags), "-DCMAKE_C_FLAGS=" + " ".join(flags),
    "-DCMAKE_EXE_LINKER_FLAGS=" + " ".join(link),
    f"-DDAWN={inputs / 'third_party/externals/dawn'}", f"-DGENERATED={Path.cwd()}",
], check=True)
subprocess.run(["ninja", "-C", build, "-j2", "procs"], check=True)
_, objects = skia.discover_dependencies(build, ["procs"])
skia.combine_into_library(args, "combined.lib", build, system, objects)
subprocess.run(["ninja", "-C", build, "-j2", "proc_control"], check=True)
