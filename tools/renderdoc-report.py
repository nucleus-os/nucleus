"""Replay paired Nucleus repair and painting fixtures with RenderDoc's Python API."""

import json
import os
from pathlib import Path
import sys


def run():
    import argparse
    import subprocess
    import tempfile

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Collider's capture directory")
    parser.add_argument("--passes", action="store_true", help="show each render area and scissor")
    parser.add_argument("--baseline", type=Path, help="require identical readbacks to this run")
    args = parser.parse_args()
    for key in ("RENDERDOC", "NUCLEUS_TEST_DRM_RENDER_NODE"):
        if not os.environ.get(key):
            parser.error(f"set {key} before replay")
    root = Path(os.environ["RENDERDOC"]).resolve()
    node = Path(os.environ["NUCLEUS_TEST_DRM_RENDER_NODE"])
    gpu = Path("/sys/class/drm", node.name, "device/device").read_text().strip()
    # The portable Linux distribution embeds its Python module in qrenderdoc.
    # Give it a private display and preferences, with no update or usage traffic.
    with tempfile.TemporaryDirectory() as home:
        config = Path(home, ".local/share/qrenderdoc/UI.config")
        config.parent.mkdir(parents=True)
        config.write_text(json.dumps(dict(rdocConfigData=1, Analytics_TotalOptOut=True,
                                          Analytics_ManualCheck=True, CheckUpdate_AllowChecks=False)))
        env = dict(HOME=home, PATH="/usr/bin:/bin", QT_QPA_PLATFORM="xcb",
                   VK_LOADER_DEVICE_ID_FILTER=gpu, NUCLEUS_REPLAY=str(args.directory.resolve()))
        if args.passes:
            env["NUCLEUS_REPLAY_PASSES"] = "1"
        if args.baseline:
            env["NUCLEUS_REPLAY_BASELINE"] = str(args.baseline.resolve())
        result = subprocess.run(["xvfb-run", "-a", "timeout", "180", str(root / "bin/qrenderdoc"),
                                 "--python", str(Path(__file__).resolve())], env=env)
        sys.exit(result.returncode)


def actions(nodes):
    for node in nodes:
        yield node
        yield from actions(node.children)


def size(extent):
    return extent.FindChild("width").AsInt(), extent.FindChild("height").AsInt()


def pixels(boxes):
    return sum(w * h for x, y, w, h in boxes)


def describe_passes(work):
    def rect(box):
        offset = box.FindChild("offset")
        x, y = offset.FindChild("x").AsInt(), offset.FindChild("y").AsInt()
        w, h = size(box.FindChild("extent"))
        return f"{w}x{h}@{x},{y}"

    for c in work:
        if c.name == "vkCmdBeginRenderPass":
            area = rect(c.FindChild("RenderPassBegin").FindChild("renderArea"))
            scissors = []
            draws = 0
        elif c.name == "vkCmdSetScissor":
            boxes = c.FindChild("pScissors")
            scissors.extend(rect(boxes.GetChild(i)) for i in range(boxes.NumChildren()))
        elif c.name in ("vkCmdDraw", "vkCmdDrawIndexed"):
            draws += 1
        elif c.name == "vkCmdEndRenderPass":
            print(f"  {area}  draws {draws}  scissors {' '.join(scissors)}")


def check_damage(controller, texture, last, written, width, height):
    """Compare only visible BGRA8 texels, ignoring padding in Graphite's scratch images."""
    import renderdoc as rd

    if texture.format.Name() != "B8G8R8A8_UNORM" or width > texture.width or height > texture.height:
        raise ValueError("expected a BGRA8 repair target")

    def image(event):
        controller.SetFrameEvent(event, True)
        return bytes(controller.GetTextureData(texture.resourceId, rd.Subresource()))

    before, after = image(0), image(last)
    changed = 0
    for y in range(height):
        for x in range(width):
            i = (y * texture.width + x) * 4
            if before[i:i + 4] != after[i:i + 4]:
                if not any(left <= x < left + w and top <= y < top + h for left, top, w, h in written):
                    raise ValueError(f"pixel ({x}, {y}) changed outside the planned write region")
                changed += 1
    return changed


def readback(controller, textures, chunks, events, targets, a):
    import renderdoc as rd

    # Follow the readback conversion to its actual input. The last
    # full-size attachment can be a cursor-free copy of the scene.
    source = a.copySource
    if source not in targets:
        draw = next(e for e in reversed(events) if e.eventId < a.eventId
                    and e.flags & rd.ActionFlags.Drawcall and e.outputs[0] == source)
        controller.SetFrameEvent(draw.eventId, True)
        inputs = controller.GetPipelineState().GetReadOnlyResources(rd.ShaderStage.Pixel)
        source, = {d.descriptor.resource for d in inputs if d.descriptor.resource in targets}

    # Read at this event: the two copies can share one padded image.
    controller.SetFrameEvent(a.eventId, True)
    tex = textures[a.copySource]
    regions = chunks[a.events[-1].chunkIndex].FindChild("pRegions")
    if regions.NumChildren() != 1 or tex.format.Name() != "R8G8B8A8_UNORM":
        raise ValueError("expected one RGBA8 readback region")
    region = regions.GetChild(0)
    width, height = size(region.FindChild("imageExtent"))
    offset = region.FindChild("imageOffset")
    x, y = offset.FindChild("x").AsInt(), offset.FindChild("y").AsInt()
    raw = bytes(controller.GetTextureData(a.copySource, rd.Subresource()))
    start = (y * tex.width + x) * 4
    data = b"".join(raw[i:i + width * 4] for i in
                    range(start, start + height * tex.width * 4, tex.width * 4))
    if not data or len(data) != width * height * 4:
        raise ValueError("incomplete replay image")
    return source, data, (width, height)


def analyze(controller, name):
    structured = controller.GetStructuredFile()
    chunks = structured.chunks
    textures = {t.resourceId: t for t in controller.GetTextures()}
    events = list(actions(controller.GetRootActions()))
    reads = [a for a in events if a.GetName(structured).startswith("vkCmdCopyImageToBuffer(")]
    if not reads:
        raise ValueError(f"{name}: no readback")
    # Graphite submits each asynchronous readback separately, sometimes
    # drawing a conversion pass first. Exclude that entire command buffer.
    first = reads[0].events[-1].chunkIndex
    stop = max(i for i in range(first) if chunks[i].name == "vkBeginCommandBuffer")
    work = [chunks[i] for i in range(stop)]
    draws = sum(c.name in ("vkCmdDraw", "vkCmdDrawIndexed") for c in work)
    barriers = sum(c.name in ("vkCmdPipelineBarrier", "vkCmdPipelineBarrier2") for c in work)
    passes = [a for a in events if a.events and a.events[-1].chunkIndex < stop
              and a.GetName(structured).startswith("vkCmdBeginRenderPass(")]
    targets = {a.outputs[0] for a in passes}
    areas = [size(c.FindChild("RenderPassBegin").FindChild("renderArea").FindChild("extent"))
             for c in work if c.name == "vkCmdBeginRenderPass"]
    if not areas or len(areas) != len(passes):
        raise ValueError(f"{name}: unrecognized render pass layout")
    copies = uploads = 0
    copied_images = set()
    for c in work:
        if c.name == "vkCmdCopyImage":
            copied_images.add(c.FindChild("destImage").AsResourceId())
        if c.name in ("vkCmdCopyImage", "vkCmdCopyBufferToImage"):
            regions = c.FindChild("pRegions")
            for i in range(regions.NumChildren()):
                upload = c.name == "vkCmdCopyBufferToImage"
                w, h = size(regions.GetChild(i).FindChild("imageExtent" if upload else "extent"))
                if upload:
                    uploads += w * h
                else:
                    copies += w * h
    meta = json.loads(name.with_suffix(".json").read_text())
    outputs = []
    output_ids = []
    for index, a in enumerate(reads):
        source, data, extent = readback(controller, textures, chunks, events, targets, a)
        output_ids.append(source)
        if index == 0:
            shown_size = extent
        reference = name.parent / (name.name + ("-copy" if index else "") + ".rgba")
        if data != reference.read_bytes():
            raise ValueError(f"{name}: replay differs from {reference.name} at event {a.eventId}")
        if "NUCLEUS_REPLAY_BASELINE" in os.environ:
            baseline = Path(os.environ["NUCLEUS_REPLAY_BASELINE"], reference.name)
            if data != baseline.read_bytes():
                raise ValueError(f"{name}: replay differs from {baseline}")
        outputs.append(data)
    if len(outputs) != (2 if name.name.startswith("repair-composed-") else 1):
        raise ValueError(f"{name}: unexpected readback count")
    written = pixels(meta["written"]) if "written" in meta else len(outputs[0]) // 4
    intermediate = (targets | copied_images).difference(output_ids)
    print(f"{name.name:32} {pixels(meta['repair']):7} {written:7} {len(passes):5} {draws:5}"
          f" {barriers:8} {copies:7} {uploads:7} {sum(w * h for w, h in areas):9}"
          f" {len(intermediate):6} {sum(textures[t].byteSize for t in intermediate):10}")
    if "NUCLEUS_REPLAY_PASSES" in os.environ:
        describe_passes(work)
    if "written" in meta:
        last = max(a.eventId for a in events if a.events and a.events[-1].chunkIndex < stop)
        changed = check_damage(controller, textures[output_ids[0]], last, meta["written"], *shown_size)
        print(f"  {changed} target pixels changed, all inside {len(meta['written'])} write rectangles")
    return outputs


def replay(name):
    import renderdoc as rd

    capture = rd.OpenCaptureFile()
    try:
        status = capture.OpenFile(str(name) + "_capture.rdc", "", None)
        if not status.OK():
            raise RuntimeError(f"{name}: {status}")
        status, controller = capture.OpenCapture(rd.ReplayOptions(), None)
        if not status.OK():
            raise RuntimeError(f"{name}: {status}")
        try:
            return analyze(controller, name)
        finally:
            controller.Shutdown()
    finally:
        capture.Shutdown()


def report(directory):
    def recordings(root):
        return {f.name for f in root.glob("*_capture.rdc")
                if f.name.startswith(("paint-", "repair-"))}

    files = recordings(directory)
    if "NUCLEUS_REPLAY_BASELINE" in os.environ:
        baseline = Path(os.environ["NUCLEUS_REPLAY_BASELINE"])
        if files != recordings(baseline):
            raise ValueError(f"{directory} and {baseline} cover different fixtures")
    pairs = {file.rsplit("-", 1)[0] for file in files}
    if not pairs:
        raise ValueError("no painting or repair pairs in " + str(directory))
    print("fixture                           repair written  pass  draw barriers copy_px  upload   area_px  temps temp_bytes")
    for pair in sorted(pairs):
        paint = pair.startswith("paint-")
        variants = ("direct", "textured") if paint else ("partial", "whole")
        left, right = [replay(directory / (pair + "-" + variant)) for variant in variants]
        for channel, a, b in zip(("shown", "copy"), left, right):
            if len(a) != len(b):
                raise ValueError(f"{pair}: different {channel} sizes")
            worst = max(abs(x - y) for x, y in zip(a, b))
            if worst > (2 if paint else 1):
                raise ValueError(f"{pair}: {channel} differs by {worst}")
            print(f"  {channel}: replay matches readbacks, maximum paired channel difference {worst}")
    if "NUCLEUS_REPLAY_BASELINE" in os.environ:
        print(f"All {len(files)} captures match the baseline readbacks byte for byte.")


if "NUCLEUS_REPLAY" in os.environ and "renderdoc" in sys.modules:
    # Return the diagnostic's exit status before Qt starts the interactive UI.
    import traceback
    sys.stdout = os.fdopen(1, "w", buffering=1)
    sys.stderr = os.fdopen(2, "w", buffering=1)
    try:
        report(Path(os.environ["NUCLEUS_REPLAY"]))
    except Exception:
        traceback.print_exc()
        os._exit(1)
    os._exit(0)
elif __name__ == "__main__":
    run()
