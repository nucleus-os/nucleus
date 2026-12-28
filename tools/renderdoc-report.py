"""Replay Nucleus encoder, native frame, repair, painting and backdrop captures with RenderDoc's Python API."""

import json
import os
from pathlib import Path
import re
import sys


def run():
    import argparse
    import subprocess
    import tempfile

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Collider's capture directory")
    parser.add_argument("--passes", action="store_true", help="verify Vulkan labels and show targets, areas and scissors")
    parser.add_argument("--bindings", action="store_true", help="trace fragment textures and reject color target feedback")
    parser.add_argument("--history", action="store_true", help="probe target writes inside and between repair rectangles")
    parser.add_argument("--baseline", type=Path, help="match encoder, painting and repair readbacks to this run")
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
        if args.bindings:
            env["NUCLEUS_REPLAY_BINDINGS"] = "1"
        if args.history:
            env["NUCLEUS_REPLAY_HISTORY"] = "1"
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


def rect(box):
    offset = box.FindChild("offset")
    x, y = offset.FindChild("x").AsInt(), offset.FindChild("y").AsInt()
    w, h = size(box.FindChild("extent"))
    return f"{w}x{h}@{x},{y}"


def describe_passes(work, events, structured):
    """Verify Graphite's labels against the render passes they enclose."""
    labels = {}
    seen = set()
    bindings = {}
    roles = {}
    for marker in events:
        name = marker.GetName(structured)
        if not name.startswith("Nucleus context="):
            continue
        match = re.fullmatch(
            r"Nucleus context=(\d+) recording=(\d+) serial=(\d+) pass=(\d+) (\d+)x(\d+)"
            r" attachment=(unknown|target|composition|pointer_blend|retained) resource=(\d+)", name)
        if not match:
            raise ValueError(f"invalid pass label: {name}")
        context, recording, _, index, width, height = map(int, match.groups()[:6])
        role, resource = match.group(7), int(match.group(8))
        if (role == "unknown") != (resource == 0):
            raise ValueError(f"inconsistent attachment: {name}")
        identity = context, recording, index
        if not context or not recording or not index or identity in seen:
            raise ValueError(f"invalid or repeated pass identity: {name}")
        seen.add(identity)
        enclosed = [a for a in actions(marker.children)
                    if a.GetName(structured).startswith("vkCmdBeginRenderPass(")]
        if len(enclosed) != 1:
            raise ValueError(f"{name} encloses {len(enclosed)} render passes")
        action, = enclosed
        chunk = action.events[-1].chunkIndex
        if chunk in labels:
            raise ValueError(f"nested pass labels at {chunk}")
        if resource and chunk < len(work):
            target = action.outputs[0]
            if bindings.setdefault((context, resource), target) != target:
                raise ValueError(f"surface changed image: {name}")
            if roles.setdefault((context, recording, role), target) != target:
                raise ValueError(f"destination changed image within a recording: {name}")
        labels[chunk] = (name, (width, height), action.outputs[0])

    for chunk, c in enumerate(work):
        if c.name == "vkCmdBeginRenderPass":
            if chunk not in labels:
                raise ValueError(f"unlabeled render pass at chunk {chunk}")
            name, extent, target = labels[chunk]
            region = c.FindChild("RenderPassBegin").FindChild("renderArea")
            if size(region.FindChild("extent")) != extent:
                raise ValueError(f"render area differs from {name}")
            area = rect(region)
            print(f"  {name} -> {target}")
            scissors = []
            instances = []
        elif c.name == "vkCmdSetScissor":
            boxes = c.FindChild("pScissors")
            scissors.extend(rect(boxes.GetChild(i)) for i in range(boxes.NumChildren()))
        elif c.name in ("vkCmdDraw", "vkCmdDrawIndexed"):
            instances.append(c.FindChild("instanceCount").AsInt())
        elif c.name == "vkCmdEndRenderPass":
            print(f"  {area}  draws {len(instances)}  instances {instances}  scissors {' '.join(scissors)}")
    return {role: target for (_, _, role), target in roles.items()}


def contains(boxes, x, y):
    return any(left <= x < left + w and top <= y < top + h for left, top, w, h in boxes)


def check_history(controller, target, last, written):
    """Probe the shown target, including writes that restore the original value."""
    import renderdoc as rd

    # Partition the bounding box at every edge. Each resulting cell is
    # entirely inside or outside. Bound expensive gap queries by cell area.
    xs = sorted({edge for x, y, w, h in written for edge in (x, x + w)})
    ys = sorted({edge for x, y, w, h in written for edge in (y, y + h)})
    gaps = sorted(((r - l) * (b - t), (l + r) // 2, (t + b) // 2)
                  for l, r in zip(xs, xs[1:]) for t, b in zip(ys, ys[1:])
                  if not contains(written, l, t))

    def writes(x, y):
        history = controller.PixelHistory(target, x, y, rd.Subresource(), rd.CompType.Typeless)
        return [p.eventId for p in history if p.eventId <= last and p.Passed()]

    controller.SetFrameEvent(last, True)
    for left, top, w, h in written:
        x, y = left + w // 2, top + h // 2
        events = writes(x, y)
        print(f"  target ({x}, {y}) passing events {events}")
        if not events:
            raise ValueError(f"no pixel history at write rectangle center ({x}, {y})")
    probes = gaps[-16:]
    for _, x, y in probes:
        events = writes(x, y)
        if events:
            raise ValueError(f"target ({x}, {y}) outside write region has passing events {events}")
    print(f"  no passing events at {len(probes)} sampled gaps")


def check_damage(controller, texture, last, written, width, height, copy=None):
    """Compare only visible BGRA8 texels, ignoring padding in Graphite's scratch images."""
    import renderdoc as rd

    if texture.format.Name() != "B8G8R8A8_UNORM" or width > texture.width or height > texture.height:
        raise ValueError(f"expected a BGRA8 repair target, got {texture.format.Name()} "
                         f"{texture.width}x{texture.height}")

    def image(event):
        controller.SetFrameEvent(event, True)
        return bytes(controller.GetTextureData(texture.resourceId, rd.Subresource()))

    before, after = image(0), image(last)
    changed = 0
    for y in range(height):
        for x in range(width):
            i = (y * texture.width + x) * 4
            if copy is not None:
                j = (y * width + x) * 4
                b, g, r, a = after[i:i + 4]
                if copy[j:j + 4] != bytes((r, g, b, a)):
                    raise ValueError(f"cursor-free copy differs from retained scene at ({x}, {y})")
            if before[i:i + 4] != after[i:i + 4]:
                if not contains(written, x, y):
                    raise ValueError(f"pixel ({x}, {y}) changed outside the planned write region")
                changed += 1
    return changed


def fragment_inputs(controller, draw):
    import renderdoc as rd

    controller.SetFrameEvent(draw.eventId, True)
    inputs = controller.GetPipelineState().GetReadOnlyResources(rd.ShaderStage.Pixel)
    return {d.descriptor.resource for d in inputs}


def describe_bindings(controller, events, textures, stop):
    import renderdoc as rd

    def label(resource):
        t = textures[resource]
        return f"{resource}({t.width}x{t.height})"

    for a in events:
        if not a.events or a.events[-1].chunkIndex >= stop:
            continue
        if a.flags & rd.ActionFlags.Drawcall:
            source = fragment_inputs(controller, a).intersection(textures)
            dest = a.outputs[0]
            if dest in source:
                raise ValueError(f"draw {a.eventId} samples its color attachment {dest}")
            inputs = ", ".join(sorted(map(label, source))) or "-"
            print(f"  draw {a.eventId}: {inputs} -> {label(dest)}")
        elif a.copySource in textures and a.copyDestination in textures:
            print(f"  copy {a.eventId}: {label(a.copySource)} -> {label(a.copyDestination)}")


def sampled_target(controller, events, targets, source, before):
    import renderdoc as rd

    draw = next(e for e in reversed(events) if e.eventId < before
                and e.flags & rd.ActionFlags.Drawcall and e.outputs[0] == source)
    target, = fragment_inputs(controller, draw).intersection(targets)
    return target


def readback(controller, textures, chunks, events, targets, a):
    import renderdoc as rd

    # Follow the readback conversion to its actual input. The last
    # full-size attachment can be a cursor-free copy of the scene.
    source = a.copySource
    if source not in targets:
        source = sampled_target(controller, events, targets, source, a.eventId)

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


def backdrop(controller, name, events, textures, chunks):
    """Backdrop captures end before readback. Compare the final FP16 attachment directly."""
    import renderdoc as rd
    import struct

    draw = next(a for a in reversed(events) if a.flags & rd.ActionFlags.Drawcall)
    target = textures[draw.outputs[0]]
    if (target.width, target.height, target.format.Name()) != (1024, 160, "R16G16B16A16_FLOAT"):
        raise ValueError(f"{name}: unexpected backdrop target {target.format.Name()}")
    copies = sum(c.name == "vkCmdCopyImage" for c in chunks)
    print(f"{name.name}: {copies} image copies")
    # Both draws in a reference take independent prefixes. The optimized
    # cases need one only for the unblurred saturation draw in cold-11.
    expected = 2 if name.name.startswith("backdrop-full-") else int(name.name == "backdrop-cold-11")
    if copies != expected:
        raise ValueError(f"{name}: expected {expected} image copies, got {copies}")
    if "NUCLEUS_REPLAY_BINDINGS" in os.environ:
        describe_bindings(controller, events, textures, len(chunks))
    controller.SetFrameEvent(events[-1].eventId, True)
    data = bytes(controller.GetTextureData(target.resourceId, rd.Subresource()))
    if len(data) != target.width * target.height * 8:
        raise ValueError(f"{name}: incomplete backdrop image")
    red, = struct.unpack_from("<e", data, (100 * target.width + 511) * 8)
    if not 0 < red < 1:
        raise ValueError(f"{name}: missing blurred edge at (511, 100)")
    return data


def sampled_images(controller, events, destination, stop):
    """Collect all fragment reads, including draws before the foreground."""
    import renderdoc as rd

    inputs = set()
    for draw in events:
        if (draw.flags & rd.ActionFlags.Drawcall and draw.events[-1].chunkIndex < stop
                and draw.outputs[0] == destination):
            inputs.update(fragment_inputs(controller, draw))
    return inputs


def stack_pixels(controller, events, textures, scene, stop, repair):
    """Only the retained stack is textured in this fixture's partial scene."""
    import renderdoc as rd

    inputs = sampled_images(controller, events, scene, stop).intersection(textures)
    if len(inputs) != 1:
        raise ValueError(f"expected one retained scene input, got {inputs}")
    image, = inputs
    texture = textures[image]
    data = bytes(controller.GetTextureData(image, rd.Subresource()))
    if texture.format.Name() != "R16G16B16A16_FLOAT" or len(data) != texture.width * texture.height * 8:
        raise ValueError(f"expected FP16 stack, got {texture.format.Name()} and {len(data)} bytes")
    samples = {}
    for left, top, w, h in repair:
        if left < 0 or top < 0 or left + w > texture.width or top + h > texture.height:
            raise ValueError("stack repair exceeds texture extent")
        for y in range(top, top + h):
            for x in range(left, left + w):
                i = (y * texture.width + x) * 8
                samples[x, y] = data[i:i + 8]
    return image, samples


def matches_readback(name, data, suffix=""):
    """Require the pixels the test read back, now and in the baseline."""
    reference = name.parent / (name.name + suffix + ".rgba")
    if data != reference.read_bytes():
        raise ValueError(f"{name}: replay differs from {reference.name}")
    if "NUCLEUS_REPLAY_BASELINE" in os.environ:
        baseline = Path(os.environ["NUCLEUS_REPLAY_BASELINE"], reference.name)
        if data != baseline.read_bytes():
            raise ValueError(f"{name}: replay differs from {baseline}")


def paintings(controller, name, events, textures, chunks, begin, start, stop):
    """The images Graphite draws for a native frame, whose commands lie from
    `start` to `stop`: in one submission before it, that nobody waits for."""
    import renderdoc as rd

    work = [c.name for c in chunks[begin:start]]
    submits = [i for i, c in enumerate(work) if c in ("vkQueueSubmit", "vkQueueSubmit2")]
    if len(submits) != (name.name == "native-painted"):
        raise ValueError(f"{name}: {len(submits)} submissions before the frame")
    if not submits:
        return set(), []
    waits = [c.name for c in chunks[begin + submits[0]:stop]
             if c.name.startswith(("vkWait", "vkQueueWaitIdle", "vkDeviceWaitIdle"))]
    copies = [c for c in work if c.startswith(("vkCmdCopyImage", "vkCmdBlit", "vkCmdResolve"))]
    if waits or copies:
        raise ValueError(f"{name}: the frame's paintings need {waits + copies}")
    # Curves go through a multisampled attachment, which resolves into the image.
    own = [a.eventId for a in events if a.events and begin <= a.events[-1].chunkIndex < start]
    written = (rd.ResourceUsage.ColorTarget, rd.ResourceUsage.ResolveDst)
    images = {i for i in textures if any(min(own) <= use.eventId <= max(own) and use.usage in written
                                         for use in controller.GetUsage(i))}
    counts = [(what, sum(c.startswith(prefix) for c in work)) for what, prefix in (
        ("passes", "vkCmdBeginRender"), ("draws", "vkCmdDraw"), ("barriers", "vkCmdPipelineBarrier"))]
    sizes = [f"{i} {textures[i].width}x{textures[i].height}, {textures[i].msSamp} samples" for i in images]
    return images, [f"  Graphite first: {', '.join(f'{key} {count}' for key, count in counts)}"
                    f" into {' and '.join(sorted(sizes))}"]


def native(controller, name, events, textures, chunks, meta):
    """Hold the native composer's submission to what it counted and what the
    test read back."""
    import renderdoc as rd

    begin = next(i for i, c in enumerate(chunks) if c.name == "Internal::Beginning of Capture")
    labeled = next(i for i in range(begin, len(chunks)) if chunks[i].name == "vkCmdBeginDebugUtilsLabelEXT"
                   and chunks[i].FindChild("Label").FindChild("pLabelName").AsString().startswith("Nucleus serial="))
    start = max(i for i in range(begin, labeled) if chunks[i].name == "vkBeginCommandBuffer")
    stop = next(i for i in range(labeled, len(chunks)) if chunks[i].name == "vkQueueSubmit2")
    painted, described = paintings(controller, name, events, textures, chunks, begin, start, stop)
    outputs = {a.events[-1].chunkIndex: a.outputs[0] for a in events
               if a.events and a.flags & rd.ActionFlags.Drawcall}
    work = dict.fromkeys(("submissions", "passes", "loads", "draws", "fills", "pipelineBinds", "descriptorBinds",
                          "barriers", "transitions", "handovers", "uploads"), 0)
    work["submissions"] = 1
    lines = described
    images = {}
    bound = {}
    serials = set()
    label = target = None
    area_px = upload_px = 0
    for index in range(start, stop):
        c = chunks[index]
        if c.name == "vkCmdBeginDebugUtilsLabelEXT":
            text = c.FindChild("Label").FindChild("pLabelName").AsString()
            match = re.fullmatch(r"Nucleus serial=(\d+) pass=(\d+) (\d+)x(\d+)"
                                 r" attachment=(target|composition|pointer_blend|retained|copy)", text)
            if not match or label:
                raise ValueError(f"{name}: invalid or nested pass label: {text}")
            label = match.group(5)
            serial, number, *extent = map(int, match.groups()[:4])
            serials.add(serial)
            if number != work["passes"] + 1 or len(serials) != 1:
                raise ValueError(f"{name}: pass out of order: {text}")
        elif c.name == "vkCmdEndDebugUtilsLabelEXT":
            label = None
        elif c.name == "vkCmdBeginRendering":
            info = c.FindChild("pRenderingInfo")
            area = info.FindChild("renderArea")
            if not label or size(area.FindChild("extent")) != tuple(extent):
                raise ValueError(f"{name}: unlabeled pass, or not of its label's size, at chunk {index}")
            attachment = info.FindChild("pColorAttachments").GetChild(0)
            load = ("load", "clear", "discard")[attachment.FindChild("loadOp").AsInt()]
            if attachment.FindChild("storeOp").AsInt() != 0:
                raise ValueError(f"{name}: {text} does not store")
            work["passes"] += 1
            work["loads"] += load == "load"
            area_px += extent[0] * extent[1]
            instances = []
            target = None
        elif c.name == "vkCmdDraw":
            work["draws"] += 1
            instances.append(c.FindChild("instanceCount").AsInt())
            if target not in (None, outputs[index]):
                raise ValueError(f"{name}: {text} draws into two images")
            target = outputs[index]
        elif c.name == "vkCmdClearAttachments":
            count = c.FindChild("rectCount").AsInt()
            work["fills"] += count
            instances.append(f"fill {count}")
        elif c.name == "vkCmdEndRendering":
            if target is not None and images.setdefault(label, target) != target:
                raise ValueError(f"{name}: two images are the {label}")
            lines.append(f"  {text} -> {target}  {rect(area)}  {load}"
                         f"  draws {len(instances)}  instances {instances}")
        elif c.name in ("vkCmdBindPipeline", "vkCmdBindDescriptorSets"):
            if c.name == "vkCmdBindPipeline":
                work["pipelineBinds"] += 1
                slot, value = "pipeline", c.FindChild("pipeline").AsResourceId()
            else:
                work["descriptorBinds"] += 1
                slot = c.FindChild("firstSet").AsInt()
                value = c.FindChild("pDescriptorSets").GetChild(0).AsResourceId()
            if bound.get(slot) == value:
                raise ValueError(f"{name}: {c.name} binds {value} again at chunk {index}")
            bound[slot] = value
        elif c.name == "vkCmdPipelineBarrier2":
            work["barriers"] += 1
            moved = c.FindChild("DependencyInfo").FindChild("pImageMemoryBarriers")
            for i in range(moved.NumChildren()):
                barrier = moved.GetChild(i)
                work["transitions"] += 1
                if barrier.FindChild("image").AsResourceId() in painted:
                    raise ValueError(f"{name}: Graphite left a painting where the composer cannot sample it")
                source, dest = (barrier.FindChild(side + "QueueFamilyIndex").AsInt() for side in ("src", "dst"))
                if source == dest:
                    continue
                work["handovers"] += 1
                # The other holder keeps every lent image in the general layout.
                foreign = [barrier.FindChild(side + "Layout").AsString()
                           for side, family in (("old", source), ("new", dest)) if family & 0xffffffff == 0xfffffffd]
                if foreign != ["VK_IMAGE_LAYOUT_GENERAL"]:
                    raise ValueError(f"{name}: a transfer from family {source} to {dest} leaves {foreign}")
                image = barrier.FindChild("image").AsResourceId()
                lines.append(f"  {'taken' if dest >= 0 else 'given back'} {image}")
        elif c.name == "vkCmdCopyBufferToImage":
            work["uploads"] += 1
            regions = c.FindChild("pRegions")
            for i in range(regions.NumChildren()):
                w, h = size(regions.GetChild(i).FindChild("imageExtent"))
                upload_px += w * h
        elif c.name.startswith(("vkCmdCopy", "vkCmdBlit", "vkCmdResolve", "vkCmdClear", "vkCmdDispatch")):
            raise ValueError(f"{name}: the composer records no {c.name}")
    for index in range(stop, len(chunks)):
        c = chunks[index]
        if c.name == "vkCmdBeginDebugUtilsLabelEXT":
            text = c.FindChild("Label").FindChild("pLabelName").AsString()
            if text.startswith(f"Nucleus serial={min(serials)} "):
                raise ValueError(f"{name}: a second submission has {text}")
    wrong = {key: (count, meta["work"][key]) for key, count in work.items() if count != meta["work"][key]}
    if wrong:
        raise ValueError(f"{name}: recorded and counted work differ: {wrong}")

    submit = chunks[stop].FindChild("pSubmits").GetChild(0)

    def points(key):
        infos = submit.FindChild(key)
        return [infos.GetChild(i).FindChild("stageMask").AsString() for i in range(infos.NumChildren())]

    waits, signals = points("pWaitSemaphoreInfos"), len(points("pSignalSemaphoreInfos"))
    if name.name == "native-lent-buffers":
        # The client's fence, and one for the display beside the timeline.
        if waits != ["VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT"] or signals != 2 or not work["handovers"]:
            raise ValueError(f"{name}: waits for {waits}, signals {signals}, {work['handovers']} handovers")

    last = max(a.eventId for a in events if a.events and a.events[-1].chunkIndex < stop)
    shown = textures[images["target"]]
    results = []
    for role, suffix in (("target", ""), ("copy", "-copy")):
        if role not in images:
            continue
        if textures[images[role]].format.Name() != "B8G8R8A8_UNORM":
            raise ValueError(f"{name}: expected a BGRA8 {role}")
        controller.SetFrameEvent(last, True)
        raw = bytes(controller.GetTextureData(images[role], rd.Subresource()))
        data = bytearray(raw)
        data[0::4], data[2::4] = raw[2::4], raw[0::4]
        results.append(bytes(data))
        matches_readback(name, results[-1], suffix)
    written = pixels(meta["written"]) if "written" in meta else shown.width * shown.height
    between = [image for role, image in images.items() if role not in ("target", "copy")]
    print(f"{name.name:32} {pixels(meta['repair']):7} {written:7} {work['passes']:5} {work['draws']:5}"
          f" {work['barriers']:8} {0:7} {upload_px:7} {area_px:9}"
          f" {len(between):6} {sum(textures[i].byteSize for i in between):10}")
    if "NUCLEUS_REPLAY_PASSES" in os.environ:
        print("\n".join(lines))
        print(f"  recorded as counted: {', '.join(f'{key} {count}' for key, count in work.items())}")
        print(f"  waits for {waits or 'nothing'}, signals {signals}")
    if "NUCLEUS_REPLAY_BINDINGS" in os.environ:
        describe_bindings(controller, events, textures, stop)

    def inputs(role):
        return sampled_images(controller, events, images[role], stop)

    if painted and not painted & inputs("target"):
        raise ValueError(f"{name}: the frame shows none of the paintings Graphite drew for it")
    if name.name == "native-pointer-copy":
        # Only the pointer moved, so the scene lies in an image drawn earlier.
        scene = inputs("copy").intersection(textures)
        if len(scene) != 1 or scene & set(images.values()):
            raise ValueError(f"{name}: expected a copy of the kept composition alone, got {scene}")
        if not scene <= inputs("pointer_blend") or not scene | {images["pointer_blend"]} <= inputs("target"):
            raise ValueError(f"{name}: expected composition -> pointer blend -> display")
    if name.name.startswith("native-stack-"):
        drawn = "retained" in images
        if drawn != (name.name == "native-stack-drawn"):
            raise ValueError(f"{name}: the retained stack was {'' if drawn else 'not '}drawn")
        stack = {i for i in inputs("composition").intersection(textures)
                 if textures[i].format.Name() == "R16G16B16A16_FLOAT"}
        if len(stack) != 1 or drawn != (images.get("retained") in stack):
            raise ValueError(f"{name}: expected the scene to sample its one retained stack, got {stack}")
    if "written" in meta:
        changed = check_damage(controller, shown, last, meta["written"], shown.width, shown.height)
        print(f"  {changed} target pixels changed, all inside {len(meta['written'])} write rectangles")
        if "NUCLEUS_REPLAY_HISTORY" in os.environ:
            check_history(controller, shown.resourceId, last, meta["written"])
    return results


def analyze(controller, name, stacks):
    structured = controller.GetStructuredFile()
    chunks = structured.chunks
    textures = {t.resourceId: t for t in controller.GetTextures()}
    events = list(actions(controller.GetRootActions()))
    if name.name.startswith("backdrop-"):
        if "NUCLEUS_REPLAY_PASSES" in os.environ:
            describe_passes(chunks, events, structured)
        return backdrop(controller, name, events, textures, chunks)
    meta = json.loads((name.parent / (name.name + ".json")).read_text())
    if meta["work"]:
        return native(controller, name, events, textures, chunks, meta)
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
    outputs = []
    output_ids = []
    for index, a in enumerate(reads):
        source, data, extent = readback(controller, textures, chunks, events, targets, a)
        output_ids.append(source)
        if index == 0:
            shown_size = extent
        matches_readback(name, data, "-copy" if index else "")
        outputs.append(data)
    if len(outputs) != (2 if name.name.startswith("repair-composed-") else 1):
        raise ValueError(f"{name}: unexpected readback count")
    written = pixels(meta["written"]) if "written" in meta else len(outputs[0]) // 4
    intermediate = (targets | copied_images).difference(output_ids)
    print(f"{name.name:32} {pixels(meta['repair']):7} {written:7} {len(passes):5} {draws:5}"
          f" {barriers:8} {copies:7} {uploads:7} {sum(w * h for w, h in areas):9}"
          f" {len(intermediate):6} {sum(textures[t].byteSize for t in intermediate):10}")
    if "NUCLEUS_REPLAY_PASSES" in os.environ:
        destinations = describe_passes(work, events, structured)
        if name.name.startswith("encoder-"):
            submits = sum(c.name in ("vkQueueSubmit", "vkQueueSubmit2") for c in work)
            pipelines = sum(c.name == "vkCmdBindPipeline" for c in work)
            print(f"  queue submits {submits}  pipeline binds {pipelines}")
        if destinations.get("target") != output_ids[0]:
            raise ValueError(f"{name}: target label disagrees with display readback")
        if name.name.startswith("repair-pointer-"):
            blend = destinations.get("pointer_blend")
            scene = destinations.get("composition")
            visible = sampled_images(controller, events, output_ids[0], stop)
            if blend not in visible or scene not in sampled_images(controller, events, blend, stop):
                raise ValueError(f"{name}: expected composition -> pointer blend -> display")
        if name.name.startswith(("repair-depart-", "repair-stack-")) or name.name.endswith("-converted-graphite"):
            source = sampled_target(controller, events, targets, output_ids[0], reads[0].eventId)
            if destinations.get("composition") != source:
                raise ValueError(f"{name}: composition label disagrees with output input")
        if name.name.startswith("repair-stack-"):
            # Drawn first, read again, drawn again once it gave way, and
            # kept for another output than the one this frame is for.
            role = {"repair-stack-1-partial": "drawn", "repair-stack-3-partial": "read",
                    "repair-stack-evicted-partial": "drawn"}.get(name.name)
            if role:
                prefix, stacks[name.name] = stack_pixels(
                    controller, events, textures, source, stop, meta["repair"])
                if role == "drawn" and destinations.get("retained") != prefix:
                    raise ValueError(f"{name}: retained label disagrees with scene input")
                if role == "read" and (
                        prefix in targets or any(e.copyDestination == prefix and e.events
                                                 and e.events[-1].chunkIndex < stop for e in events)):
                    raise ValueError(f"{name}: cache hit rewrote the sampled image")
            elif any(textures[i].format.Name() == "R16G16B16A16_FLOAT" for i in
                     sampled_images(controller, events, source, stop).intersection(textures)):
                raise ValueError(f"{name}: sampled a stack that is not its own")
            if role != "drawn" and "retained" in destinations:
                raise ValueError(f"{name}: unexpected retained write")
    if "NUCLEUS_REPLAY_BINDINGS" in os.environ:
        describe_bindings(controller, events, textures, stop)
    last = max(a.eventId for a in events if a.events and a.events[-1].chunkIndex < stop)
    if len(outputs) == 2:
        # Follow the cursor-free copy to the retained scene.
        # Its repair applies even when a fresh display image needs a full draw.
        scene = sampled_target(controller, events, targets, output_ids[1], reads[0].eventId)
        if "NUCLEUS_REPLAY_PASSES" in os.environ and destinations.get("composition") != scene:
            raise ValueError(f"{name}: composition label disagrees with cursor-free copy input")
        changed = check_damage(controller, textures[scene], last, meta["repair"], *shown_size,
                               copy=outputs[1])
        print(f"  {changed} retained scene pixels changed, all inside the scene repair")
    if "written" in meta:
        changed = check_damage(controller, textures[output_ids[0]], last, meta["written"], *shown_size)
        print(f"  {changed} target pixels changed, all inside {len(meta['written'])} write rectangles")
        if "NUCLEUS_REPLAY_HISTORY" in os.environ:
            check_history(controller, output_ids[0], last, meta["written"])
    return outputs


def replay(name, stacks=None):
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
            return analyze(controller, name, stacks)
        finally:
            controller.Shutdown()
    finally:
        capture.Shutdown()


def report(directory):
    def recordings(root):
        return {f.name for f in root.glob("*_capture.rdc")
                if f.name.startswith(("paint-", "repair-", "encoder-", "native-"))}

    files = recordings(directory)
    if "NUCLEUS_REPLAY_BASELINE" in os.environ:
        if not files:
            raise ValueError("--baseline needs encoder, painting or repair readbacks")
        baseline = Path(os.environ["NUCLEUS_REPLAY_BASELINE"])
        if files != recordings(baseline):
            raise ValueError(f"{directory} and {baseline} cover different fixtures")
    # The test itself compares a whole native frame with its redraw.
    frames = {file[:-len("_capture.rdc")] for file in files if file.startswith("native-")}
    pairs = {file.rsplit("-", 1)[0] for file in files if not file.startswith("native-")}
    if any(directory.glob("backdrop-*_capture.rdc")):
        cases = [("full-1", "cold-4", "primed-7"), ("full-2", "cold-5", "primed-8"),
                 ("full-3", "cold-6", "primed-9"), ("full-10", "cold-11")]
        for reference, *variants in cases:
            expected = replay(directory / ("backdrop-" + reference))
            for variant in variants:
                if replay(directory / ("backdrop-" + variant)) != expected:
                    raise ValueError(f"backdrop {variant} differs from {reference}")
            print(f"  backdrop {reference} matches {', '.join(variants)} byte for byte")
        if not files:
            return
    if not files:
        raise ValueError("no painting, repair, encoder, backdrop or native captures in " + str(directory))
    print("fixture                           repair written  pass  draw barriers copy_px  upload   area_px  temps temp_bytes")
    stacks = {}
    for pair in sorted(pairs):
        paint = pair.startswith("paint-")
        variants = ("direct", "textured") if paint else ("partial", "whole")
        if pair.startswith("encoder-"):
            variants = ("graphite", "vulkan")
        left, right = [replay(directory / (pair + "-" + variant), stacks) for variant in variants]
        for channel, a, b in zip(("shown", "copy"), left, right):
            if len(a) != len(b):
                raise ValueError(f"{pair}: different {channel} sizes")
            worst = max(abs(x - y) for x, y in zip(a, b))
            # The encoder test holds each of its cases to a bound of its own.
            if worst > (2 if paint else 1) and not pair.startswith("encoder-"):
                raise ValueError(f"{pair}: {channel} differs by {worst}")
            print(f"  {channel}: replay matches readbacks, maximum paired channel difference {worst}")
    for frame in sorted(frames):
        replay(directory / frame)
    # Every capture shows one stack, so however it came to hold it, its image
    # agrees with the others wherever they overlap.
    kept = sorted(stacks)
    for name in kept[1:]:
        first, other = stacks[kept[0]], stacks[name]
        overlap = first.keys() & other.keys()
        if not overlap or any(first[p] != other[p] for p in overlap):
            raise ValueError(f"retained pixels differ between {kept[0]} and {name}")
        print(f"  retained: {len(overlap)} shared FP16 pixels match across {kept[0]} and {name}")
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
